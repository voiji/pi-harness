#!/usr/bin/env bash
# extensions/claude-acct.ts under node's own TypeScript stripping, with fake
# pi-claude-subscription modules: plain node cannot resolve pi's own packages,
# which pi's loader supplies. The part against the real package is the last
# check: `pi --list-models claude-acct` with only this extension (no model call).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
FIX="$(cd "$(mktemp -d)" && pwd -P)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT
mkdir -p "$FIX/agent"

cat > "$FIX/probe.ts" <<PROBE
import ext, { splitModel, accountModels } from "$ROOT/extensions/claude-acct.ts";
import { existsSync, readlinkSync } from "node:fs";
const out: Record<string, string> = {};
out.split = JSON.stringify(splitModel("work/claude-opus-5-5"));
out.splitBare = String(splitModel("claude-opus-5-5"));
out.models = accountModels(["work", "personal"], [{ id: "m1", name: "M1" }]).map((m) => m.id + "=" + m.name).join(",");

// Fake modules: each provider records how it was made and what it streamed.
const made: any[] = [];
class FakeProvider {
	opts: any; constructor(opts: any) { this.opts = opts; made.push(this); }
	// Like ClaudeSdkProvider: the events carry the id the provider was given.
	streamSimple = (model: any) => {
		calls.push({ via: this.opts.pathToClaudeCodeExecutable, id: model.id });
		return (async function* () { const m = { model: model.id }; yield { type: "start", partial: m }; yield { type: "done", reason: "stop", message: m }; })();
	};
	shutdown() {}
}
const calls: any[] = []; const streams: any[] = [];
(globalThis as any).__claudeAcctLoad = async () => ({
	provider: { ClaudeSdkProvider: FakeProvider, API: "claude-agent-sdk" },
	models: { claudeModels: () => [{ id: "m1", name: "M1" }, { id: "m2" }] },
	prompt: { applyClaudePrompt: (ev: any, model: any) => { if (model.provider === "claude-sdk") ev.systemPromptOptions.customPrompt = "CLAUDE"; } },
	config: { resolveConfig: () => ({ maxSessions: 2 }) },
	ai: { createAssistantMessageEventStream: () => { const st = { events: [] as any[], push(e: any) { st.events.push(e); }, end() { st.events.push({ type: "end" }); } }; streams.push(st); return st; } },
});
const regs: any[] = []; const handlers: Record<string, any> = {};
await ext({ registerProvider: (n: string, c: any) => regs.push([n, c]), on: (e: string, h: any) => (handlers[e] = h) });
out.regs = regs.map(([n]) => n).join(",");
const cfg = regs[0]?.[1];
out.ids = (cfg?.models ?? []).map((m: any) => m.id).join(",");
out.links = ["work", "personal"].map((a) => existsSync("$FIX/agent/claude-acct/bin/claude-for-pi@" + a) ? readlinkSync("$FIX/agent/claude-acct/bin/claude-for-pi@" + a) : "missing").join(",");
out.maxSessions = made.map((p) => p.opts.maxSessions).join(",");
const st = cfg?.streamSimple({ id: "personal/m1", api: "x", provider: "claude-acct" }, {}, {});
await new Promise((r) => setTimeout(r, 20));
out.stream = JSON.stringify(calls[0]);
out.streamIds = (st?.events ?? []).map((e: any) => e.type + ":" + (e.partial ?? e.message ?? e.error)?.model).join(",");
const gst = cfg?.streamSimple({ id: "ghost/m1", api: "x", provider: "claude-acct" }, {}, {});
out.ghost = (gst?.events ?? []).filter((e: any) => e.type === "error").map((e: any) => e.error.errorMessage).join("|");
const ev1 = { systemPromptOptions: {} as any }; handlers.before_agent_start?.(ev1, { model: { provider: "claude-acct" } });
const ev2 = { systemPromptOptions: {} as any }; handlers.before_agent_start?.(ev2, { model: { provider: "openai" } });
out.prompt = String(ev1.systemPromptOptions.customPrompt) + "," + String(ev2.systemPromptOptions.customPrompt);
for (const [k, v] of Object.entries(out)) console.log(k + "=" + v);
PROBE

OUT="$(PI_HARNESS_ACCT_LIST="printf '%s\n' '$FIX/agent' work personal" node "$FIX/probe.ts" 2>&1)"
got() { printf '%s\n' "$OUT" | sed -n "s/^$1=//p"; }
assert_eq "$(got split)" '{"account":"work","model":"claude-opus-5-5"}' "splitModel reads the account in front of the model"
assert_eq "$(got splitBare)" "undefined" "...and a model with no account is not split"
assert_eq "$(got models)" "work/m1=M1 (work),personal/m1=M1 (personal)" "accountModels lists each model once per account"
assert_eq "$(got regs)" "claude-acct" "the factory registers one provider, claude-acct"
assert_eq "$(got ids)" "work/m1,work/m2,personal/m1,personal/m2" "...with every model under every account"
assert_eq "$(got links)" "$ROOT/bin/claude-for-pi,$ROOT/bin/claude-for-pi" "each account gets a claude-for-pi@<account> link to the shim"
assert_eq "$(got maxSessions)" "2,2" "each account provider gets the package's configuration"
assert_eq "$(got stream)" "{\"via\":\"$FIX/agent/claude-acct/bin/claude-for-pi@personal\",\"id\":\"m1\"}" \
  "a personal/m1 model streams through the personal link, with the account taken off the id"
assert_eq "$(got streamIds)" "start:personal/m1,done:personal/m1,end:undefined" \
  "...and every event it passes on names the full personal/m1 id, so pi and T3 see the account"
assert_eq "$(got ghost | grep -c 'known: work, personal')" "1" "an unknown account fails the stream and names the known accounts"
assert_eq "$(got prompt)" "CLAUDE,undefined" "the Claude preamble is applied to claude-acct models only"

OUT="$(PI_HARNESS_ACCT_LIST="printf '%s\n' '$FIX/agent'" node "$FIX/probe.ts" 2>&1)"
assert_eq "$(got regs)" "" "with no accounts, nothing is registered"
assert_eq "$(printf '%s\n' "$OUT" | grep -c '^claude-acct: no ~/.claude-<name> account folders')" "1" "...and one line says why"

# Against the real pi and the installed pi-claude-subscription: list the models.
if command -v pi >/dev/null 2>&1 && [ -d "${HOME}/.pi/agent/npm/node_modules/pi-claude-subscription" ]; then
  LIST="$(cd "$FIX" && PI_HARNESS_ACCT_LIST="printf '%s\n' '${HOME}/.pi/agent' probeacct" \
    pi -ne -e "$ROOT/extensions/claude-acct.ts" --list-models claude-acct < /dev/null 2>&1)"
  rm -f "${HOME}/.pi/agent/claude-acct/bin/claude-for-pi@probeacct"
  assert_eq "$(printf '%s\n' "$LIST" | grep -c '^claude-acct  *probeacct/claude-')" \
    "$(printf '%s\n' "$LIST" | grep -c '^claude-acct ')" "real pi lists claude-acct models, each under the account"
  assert_eq "$([ "$(printf '%s\n' "$LIST" | grep -c '^claude-acct ')" -gt 0 ] && echo some || echo none)" "some" \
    "...and the list is not empty (the real package loaded)"
else
  assert_skip "real pi lists claude-acct models" "pi or pi-claude-subscription is not installed"
fi

assert_summary
