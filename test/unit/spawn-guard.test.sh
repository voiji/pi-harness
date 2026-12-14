#!/usr/bin/env bash
# extensions/spawn-guard.ts: the decision function, run under node's own
# TypeScript stripping. The live half (pi really calls the handler and really
# blocks) cannot be exercised offline; this pins the decision it makes.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
FIX="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT

cat > "$FIX/probe.ts" <<PROBE
import guard, { checkSpawn, loadTiers } from "$ROOT/extensions/spawn-guard.ts";
const tiers = loadTiers();
const verdict = (i: object) => (checkSpawn(i, tiers) === undefined ? "allowed" : "refused");
const out: Record<string, string> = {
  tiers: String(tiers.length),
  good: verdict({ task: "t", model: "claude-acct/auto/claude-haiku-5-5", thinking: "low" }),
  suffix: verdict({ task: "t", model: "claude-acct/auto/claude-sonnet-5-5:high" }),
  resume: verdict({ task: "t", resume: "abc123" }),
  bare: verdict({ task: "t" }),
  nomodel: verdict({ task: "t", thinking: "high" }),
  nothinking: verdict({ task: "t", model: "claude-acct/auto/claude-opus-5-5" }),
  google: verdict({ task: "t", model: "google/gemini-4-argon", thinking: "low" }),
  retired: verdict({ task: "t", model: "claude-sdk/claude-haiku-5-5", thinking: "low" }),
  bridge: verdict({ task: "t", model: "claude-bridge/claude-haiku-5-5", thinking: "low" }),
  bridgeBare: verdict({ task: "t", model: "claude-bridge/", thinking: "low" }),
  bridgeNested: verdict({ task: "t", model: "claude-bridge/x/claude-haiku-5-5", thinking: "low" }),
  bridgeTable: String((checkSpawn({ task: "t" }, tiers, "claude-bridge") ?? "").includes("  claude-bridge/claude-haiku-5-5  thinking=low")),
  bridgeTableNoAcct: String(!(checkSpawn({ task: "t" }, tiers, "claude-bridge") ?? "x").includes("claude-acct/auto/")),
  acctTable: String((checkSpawn({ task: "t" }, tiers, "claude-acct") ?? "").includes("  claude-acct/auto/claude-haiku-5-5  thinking=low")),
  noprovider: verdict({ task: "t", model: "claude-haiku-5-5", thinking: "low" }),
  badlevel: verdict({ task: "t", model: "claude-acct/auto/claude-haiku-5-5", thinking: "ultra" }),
  empty: verdict({ task: "t", model: "", thinking: "" }),
  acct: verdict({ task: "t", model: "claude-acct/work/claude-haiku-5-5", thinking: "low" }),
  acctSuffix: verdict({ task: "t", model: "claude-acct/personal/claude-sonnet-5-5:high" }),
  acctBare: verdict({ task: "t", model: "claude-acct/", thinking: "low" }),
  acctNoModel: verdict({ task: "t", model: "claude-acct/work/", thinking: "low" }),
  acctNoAccount: verdict({ task: "t", model: "claude-acct//claude-haiku-5-5", thinking: "low" }),
  acctNamedInRefusal: String((checkSpawn({ task: "t", model: "google/x", thinking: "low" }, tiers) ?? "").includes("claude-acct/<account>/")),
  reasonNamesTable: String((checkSpawn({ task: "t" }, tiers) ?? "").includes("claude-acct/auto/claude-haiku-5-5  thinking=low")),
};
// The handler as pi sees it: registered on tool_call, blocks spawn only.
let handler: ((e: any) => any) | undefined;
guard({ on: (name, h) => { if (name === "tool_call") handler = h; } });
out.hookBlocks = String(handler?.({ toolName: "spawn", input: { task: "t" } })?.block === true);
out.hookPasses = String(handler?.({ toolName: "spawn", input: { task: "t", model: "claude-acct/auto/claude-haiku-5-5", thinking: "low" } }) === undefined);
out.hookBridgeTable = String((handler?.({ toolName: "spawn", input: { task: "t" } }, { model: { provider: "claude-bridge" } })?.reason ?? "").includes("claude-bridge/claude-opus-5-5"));
out.hookIgnoresOthers = String(handler?.({ toolName: "bash", input: { command: "ls" } }) === undefined);
for (const [k, v] of Object.entries(out)) console.log(k + "=" + v);
PROBE

OUT="$(PI_HARNESS_SPAWN_GUARD= node "$FIX/probe.ts" 2>&1)"; RC=$?
assert_status 0 "$RC" "the guard module loads and the probe runs under node"
got() { printf '%s\n' "$OUT" | sed -n "s/^$1=//p"; }

assert_eq "$(got tiers)" "5" "the guard reads all five rows of policy/spawn-tiers.tsv"
assert_eq "$(got good)" "allowed" "a claude-acct/auto model with a thinking level is allowed"
assert_eq "$(got suffix)" "allowed" "pi's provider/id:level form counts as naming the level"
assert_eq "$(got resume)" "allowed" "a resume needs no model: the session already recorded one"
assert_eq "$(got bare)" "refused" "a spawn with neither model nor thinking is refused"
assert_eq "$(got nomodel)" "refused" "a spawn with no model is refused"
assert_eq "$(got nothinking)" "refused" "a spawn with no thinking level is refused"
assert_eq "$(got google)" "refused" "a non-Claude model is refused"
assert_eq "$(got bridge)" "allowed" "a claude-bridge/<model> model is allowed (the core set's provider)"
assert_eq "$(got bridgeBare)" "refused" "claude-bridge/ with no model is refused"
assert_eq "$(got bridgeNested)" "refused" "claude-bridge/<x>/<model> is refused: the bridge has no account part"
assert_eq "$(got bridgeTable)" "true" "a caller on claude-bridge is shown the tiers as claude-bridge/<model>"
assert_eq "$(got bridgeTableNoAcct)" "true" "...and no claude-acct model it could not reach"
assert_eq "$(got acctTable)" "true" "a caller on claude-acct is shown the tiers as written"
assert_eq "$(got hookBridgeTable)" "true" "the hook reads the caller's provider from pi's context"
assert_eq "$(got retired)" "refused" "a model on the retired claude-sdk provider is refused: the child could not start"
assert_eq "$(got noprovider)" "refused" "a model with no provider prefix is refused"
assert_eq "$(got badlevel)" "refused" "an unknown thinking level is refused"
assert_eq "$(got empty)" "refused" "empty strings are not a model and a level"
assert_eq "$(got acct)" "allowed" "a claude-acct/<account>/<model> model is allowed"
assert_eq "$(got acctSuffix)" "allowed" "...also with the :level suffix"
assert_eq "$(got acctBare)" "refused" "claude-acct/ alone is refused"
assert_eq "$(got acctNoModel)" "refused" "claude-acct/<account>/ with no model is refused"
assert_eq "$(got acctNoAccount)" "refused" "claude-acct/ with an empty account is refused"
assert_eq "$(got acctNamedInRefusal)" "true" "the refusal names the claude-acct form too"
assert_eq "$(got reasonNamesTable)" "true" "the refusal carries the routing table, so the retry can choose"
assert_eq "$(got hookBlocks)" "true" "the tool_call handler blocks a bare spawn"
assert_eq "$(got hookPasses)" "true" "the tool_call handler passes a well-formed spawn"
assert_eq "$(got hookIgnoresOthers)" "true" "the tool_call handler leaves other tools alone"

# The off switch really registers nothing.
cat > "$FIX/off.ts" <<PROBE
import guard from "$ROOT/extensions/spawn-guard.ts";
let n = 0; guard({ on: () => { n++; } }); console.log(n);
PROBE
assert_eq "$(PI_HARNESS_SPAWN_GUARD=off node "$FIX/off.ts" 2>&1)" "0" "PI_HARNESS_SPAWN_GUARD=off registers no handler"
assert_eq "$(PI_HARNESS_SPAWN_GUARD= node "$FIX/off.ts" 2>&1)" "1" "...and without it exactly one is registered"

assert_summary
