#!/usr/bin/env bash
# extensions/claude-acct.ts under node's own TypeScript stripping, with a fake
# bridge model list, a fake pi model registry and a fake account decision: plain
# node cannot resolve pi's own packages, which pi's loader supplies. The part
# against the real packages is the last check: `pi --list-models claude-acct`
# with only this extension (no model call). The decision itself is
# `claude-for-pi --print-dir` (test/unit/print-dir.test.sh).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
FIX="$(cd "$(mktemp -d)" && pwd -P)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT
mkdir -p "$FIX/agent"

cat > "$FIX/probe.ts" <<PROBE
import ext, { splitModel, accountModels, parseDecision, requestEnv } from "$ROOT/extensions/claude-acct.ts";
const out: Record<string, string> = {};
out.split = JSON.stringify(splitModel("work/claude-opus-5-5"));
out.splitBare = String(splitModel("claude-opus-5-5"));
out.models = accountModels(["work", "personal"], [{ id: "m1", name: "M1" }]).map((m) => m.id + "=" + m.name).join(",");
out.parse = JSON.stringify(parseDecision("/h/.claude-work\n-ANTHROPIC_API_KEY\n-NODE_OPTIONS\n"));
try { parseDecision("claude-for-pi: no account"); out.parseBad = "accepted"; } catch { out.parseBad = "refused"; }
out.env = JSON.stringify(requestEnv({ dir: "/h/.claude-p", remove: ["ANTHROPIC_API_KEY", "USERPROFILE", "HOME"] }, { HTTPS_PROXY: "p", CLAUDE_CONFIG_DIR: "/x" }));

const decisions: any[] = []; const sent: any[] = [];
(globalThis as any).__claudeAcctDecide = async (account: string | undefined) => {
	decisions.push(account ?? "(auto)");
	if (account === "broken") throw new Error("claude-for-pi: no account resolved (exit 78)");
	return { dir: "/h/.claude-" + (account ?? "work"), remove: ["ANTHROPIC_API_KEY"] };
};
(globalThis as any).__claudeAcctLoad = async () => ({
	models: [{ id: "m1", name: "M1" }, { id: "m2" }],
	ai: { createAssistantMessageEventStream: () => { const st = { events: [] as any[], push(e: any) { st.events.push(e); }, end() { st.events.push({ type: "end" }); } }; return st; } },
});
// Like the bridge: the events carry the bare id and the bridge's own provider name.
const registry = {
	find: (p: string, id: string) => (p === "claude-bridge" && id !== "nope" ? { provider: p, id, api: "claude-bridge" } : undefined),
	streamSimple: (model: any, _c: any, options: any) => {
		sent.push({ provider: model.provider, id: model.id, env: options.env, sessionId: options.sessionId });
		return (async function* () { const m = { model: model.id, provider: "claude-bridge", api: "claude-bridge" }; yield { type: "start", partial: m }; yield { type: "done", reason: "stop", message: m }; })();
	},
};
const regs: any[] = []; const handlers: Record<string, any> = {};
await ext({ registerProvider: (n: string, c: any) => regs.push([n, c]), on: (e: string, h: any) => (handlers[e] = h) });
out.regs = regs.map(([n]) => n).join(",");
const cfg = regs[0]?.[1];
out.ids = (cfg?.models ?? []).map((m: any) => m.id).join(",");
const run = async (id: string, opts: any = {}) => { const st = cfg.streamSimple({ id, api: "claude-acct", provider: "claude-acct" }, {}, opts); await new Promise((r) => setTimeout(r, 30)); return st.events; };
out.early = (await run("work/m1")).filter((e: any) => e.type === "error").map((e: any) => e.error.errorMessage).join("|");
handlers.session_start?.({}, { modelRegistry: registry });
const ev = await run("personal/m1", { sessionId: "s1", env: { HTTPS_PROXY: "p" } });
out.sent = JSON.stringify(sent[0]);
out.events = ev.map((e: any) => e.type + ":" + (e.partial ?? e.message ?? e.error)?.model + ":" + (e.partial ?? e.message ?? {}).provider + ":" + (e.partial ?? e.message ?? {}).api).join(",");
await run("auto/m2");
out.auto = decisions.join(",") + " " + sent[1]?.env?.CLAUDE_CONFIG_DIR + " " + sent[1]?.id;
// Goes red when: a tool-result request in the same turn decides again, or a new user
// turn reuses the last turn's decision.
const n0 = decisions.length;
const turn = (role: string) => cfg.streamSimple({ id: "work/m1", api: "claude-acct", provider: "claude-acct" }, { messages: [{ role }] }, { sessionId: "s9" });
turn("user"); await new Promise((r) => setTimeout(r, 30));
turn("toolResult"); await new Promise((r) => setTimeout(r, 30));
turn("toolResult"); await new Promise((r) => setTimeout(r, 30));
turn("user"); await new Promise((r) => setTimeout(r, 30));
out.perTurn = String(decisions.length - n0);
out.ghost = (await run("ghost/m1")).filter((e: any) => e.type === "error").map((e: any) => e.error.errorMessage).join("|");
out.nomodel = (await run("work/nope")).filter((e: any) => e.type === "error").map((e: any) => e.error.errorMessage).join("|");
const bash = { toolName: "bash", input: {} as any }; handlers.tool_call?.(bash, { model: { provider: "claude-acct" } });
const bashOther = { toolName: "bash", input: {} as any }; handlers.tool_call?.(bashOther, { model: { provider: "openai" } });
const bashBg = { toolName: "bash", input: { background: true } as any }; handlers.tool_call?.(bashBg, { model: { provider: "claude-acct" } });
out.timeout = [bash.input.timeout, bashOther.input.timeout, bashBg.input.timeout].map(String).join(",");
for (const [k, v] of Object.entries(out)) console.log(k + "=" + v);
PROBE

OUT="$(PI_HARNESS_ACCT_LIST="printf '%s\n' '$FIX/agent' work personal broken" node "$FIX/probe.ts" 2>&1)"
got() { printf '%s\n' "$OUT" | sed -n "s/^$1=//p"; }
assert_eq "$(got split)" '{"account":"work","model":"claude-opus-5-5"}' "splitModel reads the account in front of the model"
assert_eq "$(got splitBare)" "undefined" "...and a model with no account is not split"
assert_eq "$(got models)" "work/m1=M1 (work),personal/m1=M1 (personal)" "accountModels lists each model once per account"
assert_eq "$(got parse)" '{"dir":"/h/.claude-work","remove":["ANTHROPIC_API_KEY","NODE_OPTIONS"]}' "parseDecision reads the folder and the dropped variables"
assert_eq "$(got parseBad)" "refused" "...and refuses output with no folder"
assert_eq "$(got env)" '{"HTTPS_PROXY":"p","CLAUDE_CONFIG_DIR":"/h/.claude-p","ANTHROPIC_API_KEY":""}' \
  "requestEnv keeps the caller's env, sets the folder over any inherited one, blanks each dropped variable, never HOME or USERPROFILE (the bridge refuses them)"
assert_eq "$(got regs)" "claude-acct" "the factory registers one provider, claude-acct"
assert_eq "$(got ids)" "auto/m1,auto/m2,work/m1,work/m2,personal/m1,personal/m2,broken/m1,broken/m2" \
  "...with every bridge model under auto and under every account"
assert_eq "$(got early | grep -c 'no pi session yet')" "1" "a request before session_start fails with the reason"
# Goes red when: the request does not reach the bridge model, loses the caller's options,
# or misses the account's folder or the removed variables.
assert_eq "$(got sent)" '{"provider":"claude-bridge","id":"m1","env":{"HTTPS_PROXY":"p","ANTHROPIC_API_KEY":"","CLAUDE_CONFIG_DIR":"/h/.claude-personal"},"sessionId":"s1"}' \
  "personal/m1 goes to claude-bridge/m1 with the personal folder in its env and the caller's options"
assert_eq "$(got events)" "start:personal/m1:claude-acct:claude-bridge,done:personal/m1:claude-acct:claude-bridge,end:undefined:undefined:undefined" \
  "...and every event names claude-acct and the full personal/m1 id, and keeps the bridge's api"
assert_eq "$(got auto)" "personal,(auto) /h/.claude-work m2" "auto/m2 asks for a decision with no account and sends its folder"
assert_eq "$(got perTurn)" "2" "one account decision per user turn: tool-result requests reuse it"
assert_eq "$(got ghost | grep -c 'known: auto, work, personal, broken')" "1" "an unknown account fails the stream and names the known accounts"
assert_eq "$(got nomodel | grep -c 'pi-claude-bridge has no model nope')" "1" "a model the bridge lacks fails the stream"
assert_eq "$(got timeout)" "120,undefined,undefined" "bash gets the 120 s default under claude-acct only, and not in the background"

OUT="$(PI_HARNESS_ACCT_LIST="printf '%s\n' '$FIX/agent'" node "$FIX/probe.ts" 2>&1)"
assert_eq "$(got regs)" "" "with no accounts, nothing is registered"
assert_eq "$(printf '%s\n' "$OUT" | grep -c '^claude-acct: no ~/.claude-<name> account folders')" "1" "...and one line says why"

# Against the real pi and the installed pi-claude-bridge: list the models.
AG="${HOME}/.pi/agent"
if command -v pi >/dev/null 2>&1 && { [ -d "$AG/git/github.com/voiji/pi-claude-bridge/src" ] || [ -d "$AG/npm/node_modules/pi-claude-bridge/src" ]; }; then
  LIST="$(cd "$FIX" && PI_HARNESS_ACCT_LIST="printf '%s\n' '$AG' probeacct" \
    pi -ne -e "$ROOT/extensions/claude-acct.ts" --list-models claude-acct < /dev/null 2>&1)"
  assert_eq "$(printf '%s\n' "$LIST" | grep -c '^claude-acct  *\(auto\|probeacct\)/claude-')" \
    "$(printf '%s\n' "$LIST" | grep -c '^claude-acct ')" "real pi lists claude-acct models, each under auto or the account"
  assert_eq "$([ "$(printf '%s\n' "$LIST" | grep -c '^claude-acct  *probeacct/')" -gt 0 ] && echo some || echo none)" "some" \
    "...and the list is not empty (the real bridge's models loaded)"
else
  assert_skip "real pi lists claude-acct models" "pi or pi-claude-bridge is not installed in $AG"
fi

assert_summary
