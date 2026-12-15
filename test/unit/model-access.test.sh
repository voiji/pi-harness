#!/usr/bin/env bash
# Model access: an account can refuse a model while under its usage limit (work and
# Fable, "requires usage credits"). Three parts:
#   1. lib/model-access.sh, the learned store both routes read.
#   2. bin/claude-for-pi --model <id>: skips an account that refuses the model; exit 79
#      when none can run it.
#   3. extensions/claude-acct.ts: retries a refusal on another account, then steps down
#      policy/model-fallback.tsv. Fake bridge and fake decision, as in claude-acct.test.sh.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"

REAL_HOME="$HOME"   # node can be a version-manager shim that needs the real HOME
FIXHOME="$(cd "$(mktemp -d)" && pwd -P)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIXHOME"' EXIT
export HOME="$FIXHOME"
export PI_HARNESS_TEST_AGENT_DIR="$FIXHOME/.pi/agent"
mkdir -p "$PI_HARNESS_TEST_AGENT_DIR" "$FIXHOME/.claude-work" "$FIXHOME/.claude-personal" \
  "$FIXHOME/free" "$FIXHOME/workpin" "$FIXHOME/bin"
printf 'personal\n' > "$PI_HARNESS_TEST_AGENT_DIR/account"
printf 'LANE_ACCOUNT=work\n' > "$FIXHOME/workpin/.lane-env"
. "$ROOT/lib/accounts.sh"; . "$ROOT/lib/model-access.sh"
STORE="$PI_HARNESS_TEST_AGENT_DIR/model-access"

# 1. The store
denied() { access_denied "$@" && echo yes || echo no; }
assert_eq "$(denied work claude-fable-5-2)" "no" "an empty store denies nothing"
access_deny work claude-fable-5-2
assert_eq "$(denied work claude-fable-5-2)" "yes" "access_deny records the pair"
assert_eq "$(denied work claude-opus-5-5)$(denied personal claude-fable-5-2)" "nono" "...and only that pair"
access_deny work claude-fable-5-2
assert_eq "$(grep -c '^work	claude-fable-5-2	' "$STORE")" "1" "denying the same pair again keeps one row"
printf 'personal\tclaude-fable-5-1\t1000\n' >> "$STORE"
assert_eq "$(denied personal claude-fable-5-1)" "no" "a row older than the TTL does not deny"
access_deny personal claude-haiku-5-5
assert_eq "$(grep -c 'claude-fable-5-1' "$STORE")" "0" "...and the next write drops it"
assert_eq "$(PI_HARNESS_ACCESS_TTL=0 bash -c ". '$ROOT/lib/accounts.sh'; . '$ROOT/lib/model-access.sh'; access_denied work claude-fable-5-2 && echo yes || echo no")" "no" \
  "PI_HARNESS_ACCESS_TTL=0 expires every denial at once"
assert_eq "$(access_deny 'we/rd' m && echo ok || echo refused)$(access_deny work 'm 1' && echo ok || echo refused)" "refusedrefused" \
  "access_deny refuses an account or model name that could break a row"
assert_eq "$(acct_name_of_dir "$FIXHOME/.claude-work")" "work" "acct_name_of_dir reads the account of a folder"
assert_eq "$(acct_name_of_dir /elsewhere/.claude-work || echo none)$(acct_name_of_dir "$FIXHOME/.claude-default" || echo none)" "nonenone" \
  "...and refuses a folder outside HOME and the default account"
: > "$STORE"

# 2. claude-for-pi --model. The stub limitswap moves personal to work, like the real one with
# personal hot, and reads usage from $LS_STATUS.
cat > "$FIXHOME/bin/limitswap" <<'STUB'
#!/bin/sh
case "$1" in
  pick) printf '%s\n' "$*" >> "$LIMITSWAP_ARGS"
        case "$*" in *--keep*) shift 2; printf '%s\n' "$2" ;; *) printf '%s\n' "$HOME/.claude-work" ;; esac ;;
  status) cat "$LS_STATUS" ;;
esac
STUB
chmod +x "$FIXHOME/bin/limitswap"
printf '[{"account":"work","pct":9,"weekly_pct":21},{"account":"personal","pct":0,"weekly_pct":95}]\n' > "$FIXHOME/status-hot"
printf '[{"account":"work","pct":9,"weekly_pct":21},{"account":"personal","pct":0,"weekly_pct":100}]\n' > "$FIXHOME/status-full"
shim() { # <cwd> [args...] -> line 1 of the decision, then rc=<exit>
  local cwd="$1"; shift
  (cd "$cwd" && LIMITSWAP_ARGS="$FIXHOME/args" LS_STATUS="${LS_STATUS:-$FIXHOME/status-hot}" PATH="$FIXHOME/bin:$PATH" \
    bash "$ROOT/bin/claude-for-pi" "$@" >"$FIXHOME/stdout" 2>"$FIXHOME/stderr"; echo "rc=$?" >> "$FIXHOME/stdout")
  sed -n '1p;$p' "$FIXHOME/stdout" | awk 'NR==1 && /^rc=/ {print; exit} {print}' | uniq
}

assert_eq "$(shim "$FIXHOME/free" --model claude-fable-5-2)" "$(printf '%s\nrc=0' "$FIXHOME/.claude-work")" \
  "no denial known: limitswap's move to work stands"
access_deny work claude-fable-5-2
: > "$FIXHOME/args"
assert_eq "$(shim "$FIXHOME/free" --model claude-fable-5-2)" "$(printf '%s\nrc=0' "$FIXHOME/.claude-personal")" \
  "work refuses fable: the request runs on personal, hot but not full"
assert_eq "$(grep -c 'work refuses claude-fable-5-2; this request runs on personal' "$FIXHOME/stderr")" "1" "...and one stderr line says so"
assert_eq "$(grep -c -- "--config-dir $FIXHOME/.claude-personal --print-dir --record-pid .* --keep" "$FIXHOME/args")" "1" \
  "...and limitswap records personal for this pi process"
assert_eq "$(shim "$FIXHOME/free" --model claude-opus-5-5)" "$(printf '%s\nrc=0' "$FIXHOME/.claude-work")" \
  "a model work does not refuse still goes to work"
assert_eq "$(shim "$FIXHOME/free")" "$(printf '%s\nrc=0' "$FIXHOME/.claude-work")" "with no --model, nothing changes"
assert_eq "$(LS_STATUS="$FIXHOME/status-full" shim "$FIXHOME/free" --model claude-fable-5-2 | tail -1)" "rc=79" \
  "work refuses and personal is full: exit 79"
assert_eq "$(grep -c 'no account here can run claude-fable-5-2 (refused by: work ; full: personal' "$FIXHOME/stderr")" "1" \
  "...and the reason names who refused and who is full"
assert_eq "$(shim "$FIXHOME/free" --account work --model claude-fable-5-2 | tail -1)" "rc=79" "a fixed account that refuses never moves: exit 79"
assert_eq "$(grep -c 'this fixed account does not move' "$FIXHOME/stderr")" "1" "...and says it is fixed"
assert_eq "$(shim "$FIXHOME/workpin" --model claude-fable-5-2 | tail -1)" "rc=79" "a lane pinned to work never moves: exit 79"
assert_eq "$(grep -c 'this lane-pinned account does not move' "$FIXHOME/stderr")" "1" "...and says it is pinned"
access_deny personal claude-fable-5-2
assert_eq "$(shim "$FIXHOME/free" --model claude-fable-5-2 | tail -1)" "rc=79" "both accounts refuse: exit 79"
assert_eq "$(PI_HARNESS_ACCESS_TTL=0 shim "$FIXHOME/free" --model claude-fable-5-2)" "$(printf '%s\nrc=0' "$FIXHOME/.claude-work")" \
  "expired denials: back to limitswap's pick"
: > "$STORE"

# 3. claude-acct: retry on a refusal, then fall back.
cat > "$FIXHOME/probe.ts" <<PROBE
import ext, { isAccessRefusal, parseFallbacks, nextModel } from "$ROOT/extensions/claude-acct.ts";
const out: Record<string, string> = {};
out.refusal = [isAccessRefusal("Claude quota exceeded — rate limit — resets 1:00:00 AM: Fable 5.2 requires usage credits. Switch to another model to continue."),
  isAccessRefusal("Claude quota exceeded — rate limit (five_hour) — resets 6:30 PM: You're out of extra usage"), isAccessRefusal(undefined)].join(",");
const table = parseFallbacks("# c\nclaude-fable-5-2\tclaude-opus-5-5\nclaude-opus-5-5\tclaude-sonnet-5-5\n\n");
out.table = [...table].map(([a, b]) => a + ">" + b).join(",");
out.next = [nextModel("claude-fable-5-2", table, new Set()), nextModel("claude-opus-5-5", table, new Set(["claude-sonnet-5-5"])), nextModel("x", table, new Set())].map(String).join(",");

// Accounts that refuse a model, as the real store would hold them after a refusal.
const refuses: Record<string, string[]> = JSON.parse(process.env.REFUSES ?? "{}");
const denied = new Set<string>(); const decisions: string[] = []; const sent: string[] = []; const denies: string[] = [];
(globalThis as any).__claudeAcctDeny = async (dir: string, model: string) => { denies.push(dir.split("-").pop() + ":" + model); denied.add(dir.split("-").pop() + ":" + model); };
(globalThis as any).__claudeAcctDecide = async (account: string | undefined, model: string) => {
	decisions.push((account ?? "auto") + ":" + model);
	const order = account ? [account] : ["work", "personal"];
	const pick = order.find((a) => !denied.has(a + ":" + model));
	if (!pick) throw Object.assign(new Error("claude-for-pi: no account here can run " + model + " (exit 79)"), { code: 79 });
	return { dir: "/h/.claude-" + pick, remove: [] };
};
(globalThis as any).__claudeAcctLoad = async () => ({
	models: [{ id: "claude-fable-5-2" }, { id: "claude-opus-5-5" }, { id: "claude-sonnet-5-5" }],
	ai: { createAssistantMessageEventStream: () => { const st = { events: [] as any[], push(e: any) { st.events.push(e); }, end() { st.events.push({ type: "end" }); } }; return st; } },
});
const registry = {
	find: (p: string, id: string) => (p === "claude-bridge" ? { provider: p, id, api: "claude-bridge" } : undefined),
	streamSimple: (model: any, _c: any, options: any) => {
		const acct = String(options.env.CLAUDE_CONFIG_DIR).split("-").pop()!;
		sent.push(acct + ":" + model.id);
		const m = () => ({ model: model.id, provider: "claude-bridge", api: "claude-bridge" });
		return (async function* () {
			yield { type: "start", partial: m() };
			if ((refuses[acct] ?? []).includes(model.id)) {
				yield { type: "error", reason: "error", error: { ...m(), errorMessage: "Claude quota exceeded — rate limit — resets 1:00:00 AM: Fable 5.2 requires usage credits. Switch to another model to continue." } };
				return;
			}
			yield { type: "text_delta", partial: m() };
			yield { type: "done", reason: "stop", message: m() };
		})();
	},
};
const regs: any[] = []; const handlers: Record<string, any> = {};
await ext({ registerProvider: (n: string, c: any) => regs.push([n, c]), on: (e: string, h: any) => (handlers[e] = h) });
handlers.session_start?.({}, { modelRegistry: registry });
const cfg = regs[0][1];
const run = async (id: string, role = "user", sessionId = "s1") => {
	const st = cfg.streamSimple({ id, api: "claude-acct", provider: "claude-acct" }, { messages: [{ role }] }, { sessionId });
	await new Promise((r) => setTimeout(r, 40));
	return st.events.map((e: any) => e.type + (e.type === "end" ? "" : "@" + (e.partial ?? e.message ?? e.error)?.model)).join(",");
};
out.first = await run("auto/claude-fable-5-2");
out.firstSent = sent.join(","); out.firstDenies = denies.join(",");
sent.length = 0;
out.second = await run("auto/claude-fable-5-2");
out.secondSent = sent.join(",");
for (const k of Object.keys(out)) console.log(k + "=" + out[k]);
console.log("SPLIT");
PROBE
probe() { HOME="$REAL_HOME" node "$FIXHOME/probe.ts" 2>"$FIXHOME/node-stderr" || cat "$FIXHOME/node-stderr" >&2; }
got() { printf '%s\n' "$OUT" | sed -n "s/^$1=//p" | head -1; }
OUT="$(PI_HARNESS_ACCT_LIST="printf '%s\n' '$FIXHOME/agent' work personal" REFUSES='{"work":["claude-fable-5-2"]}' probe)"
assert_eq "$(got refusal)" "true,false,false" "a 'requires usage credits' error is a refusal; an exhausted plan is not"
assert_eq "$(got table)" "claude-fable-5-2>claude-opus-5-5,claude-opus-5-5>claude-sonnet-5-5" "parseFallbacks reads the table and skips comments"
assert_eq "$(got next)" "claude-opus-5-5,undefined,undefined" "nextModel steps down, never to a model already tried"
assert_eq "$(got first)" "start@auto/claude-fable-5-2,text_delta@auto/claude-fable-5-2,done@auto/claude-fable-5-2,end" \
  "work refuses fable: the caller sees one clean stream, with no error and no second start"
assert_eq "$(got firstSent)" "work:claude-fable-5-2,personal:claude-fable-5-2" "...because the request ran again on personal"
assert_eq "$(got firstDenies)" "work:claude-fable-5-2" "...and the refusal was recorded"
assert_eq "$(got secondSent)" "personal:claude-fable-5-2" "the next turn goes to personal directly"

OUT="$(PI_HARNESS_ACCT_LIST="printf '%s\n' '$FIXHOME/agent' work personal" REFUSES='{"work":["claude-fable-5-2"],"personal":["claude-fable-5-2"]}' probe)"
assert_eq "$(got first)" "start@auto/claude-opus-5-5,text_delta@auto/claude-opus-5-5,done@auto/claude-opus-5-5,end" \
  "both refuse fable: the request falls back to opus, and its events name opus"
assert_eq "$(got firstSent)" "work:claude-fable-5-2,personal:claude-fable-5-2,work:claude-opus-5-5" "...after trying fable on each account once"
assert_eq "$(grep -c 'falling back to claude-opus-5-5' "$FIXHOME/node-stderr")" "2" "...and each of the two turns writes one stderr line naming the fallback"
assert_eq "$(got secondSent)" "work:claude-opus-5-5" "the next turn knows both refusals and goes to opus with no bridge call for fable"

OUT="$(PI_HARNESS_MODEL_FALLBACK=off PI_HARNESS_ACCT_LIST="printf '%s\n' '$FIXHOME/agent' work personal" REFUSES='{"work":["claude-fable-5-2"],"personal":["claude-fable-5-2"]}' probe)"
assert_eq "$(got first | grep -c '^error@auto/claude-fable-5-2,end$')" "1" "PI_HARNESS_MODEL_FALLBACK=off: the request fails instead"

OUT="$(PI_HARNESS_ACCT_LIST="printf '%s\n' '$FIXHOME/agent' work personal" REFUSES='{"work":["claude-fable-5-2","claude-opus-5-5","claude-sonnet-5-5"],"personal":["claude-fable-5-2","claude-opus-5-5","claude-sonnet-5-5"]}' probe)"
assert_eq "$(got first | grep -c '^start@auto/claude-haiku-5-5\|^error@')" "1" "when every model refuses, the chain ends in a single result, not a loop"

assert_summary
