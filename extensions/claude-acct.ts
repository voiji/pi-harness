// claude-acct: Claude models on a chosen account, named claude-acct/<account>/<model>,
// and claude-acct/auto/<model>, which takes the account from the folder or a lane pin,
// as a plain `claude` started through bin/claude-for-pi does.
//
// Each request goes to pi-claude-bridge through pi's model registry, with the account's
// config folder as CLAUDE_CONFIG_DIR in the request's env (bridge PR #316). The bridge
// keeps that request's Claude Code session under the folder, and copies the conversation
// in when the session is not there, so an account can change between two requests.
// `bin/claude-for-pi --print-dir` makes the decision, so the account rules stay in one
// place for both routes: the lane pin, no fallback to ~/.claude, the limitswap pick and
// its record for this pi process, and the allowlist of variables claude may see (each
// variable it drops is removed from the request env as well).
//
// Model access: an account can be under its limit and still refuse a model (work and
// Fable: "requires usage credits"). When the bridge returns that refusal before any
// output, the pair goes into the store in lib/model-access.sh and the same request runs
// again; claude-for-pi --model then skips that account. When no account can run the
// model (claude-for-pi exit 79), the request steps down policy/model-fallback.tsv, and
// its events name the model that ran. PI_HARNESS_MODEL_FALLBACK=off turns that step off.
//
// The model name is the one value that reaches every pi-actors child, pane or background,
// and that a spawn can set per child. The account list comes from lib/accounts.sh in one
// bash call, so the ~/.claude-<name> rule stays in one place too.
import { execFile, execFileSync } from "node:child_process";
import { existsSync, readFileSync, realpathSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

export const PROVIDER = "claude-acct";
/** The account name that means: decide from the folder, as plain claude does. */
export const AUTO = "auto";
const BRIDGE = "claude-bridge";

/** "work/claude-opus-5-5" -> { account: "work", model: "claude-opus-5-5" }. */
export function splitModel(id: string): { account: string; model: string } | undefined {
	const i = id.indexOf("/");
	return i > 0 && i < id.length - 1 ? { account: id.slice(0, i), model: id.slice(i + 1) } : undefined;
}

/** Every base model once per account, with the account in front of the id. */
export function accountModels<M extends { id: string; name?: string }>(names: string[], base: M[]): M[] {
	return names.flatMap((a) => base.map((m) => ({ ...m, id: `${a}/${m.id}`, name: `${m.name ?? m.id} (${a})` })));
}

/** One bash call: line 1 is the agent folder, then one account name per line. */
export function kitFacts(kit: string): { agentDir: string; accounts: string[] } {
	const script = process.env.PI_HARNESS_ACCT_LIST ?? `. "${kit}/lib/accounts.sh"; pi_agent_dir || exit 1; acct_list`;
	const [agentDir = "", ...accounts] = execFileSync("bash", ["-c", script], { encoding: "utf8", timeout: 5000 })
		.split("\n")
		.map((s: string) => s.trim())
		.filter(Boolean);
	return { agentDir, accounts };
}

export type Decision = { dir: string; remove: string[] };

/** The output of `claude-for-pi --print-dir`: the folder, then "-NAME" per dropped variable. */
export function parseDecision(text: string): Decision {
	const lines = text.split("\n").map((s) => s.trim()).filter(Boolean);
	const dir = lines[0] ?? "";
	if (!dir.startsWith("/")) throw new Error(`claude-for-pi --print-dir printed no folder (${JSON.stringify(text.slice(0, 200))})`);
	return { dir, remove: lines.slice(1).filter((l) => l.startsWith("-")).map((l) => l.slice(1)) };
}

// The bridge reads Claude Code's session files through pi's own values of these and
// fails a request whose env names them; Claude Code needs HOME anyway.
const KEEP = new Set(["HOME", "USERPROFILE"]);

/** The request env: the caller's, the account's folder, and "" (remove) for each dropped variable. */
export function requestEnv(d: Decision, base: Record<string, string> = {}): Record<string, string> {
	const env: Record<string, string> = { ...base };
	for (const name of d.remove) if (!KEEP.has(name.toUpperCase())) env[name] = "";
	env.CLAUDE_CONFIG_DIR = d.dir;
	return env;
}

/** claude-for-pi's exit code when no account here can run the model. */
export const MODEL_UNAVAILABLE = 79;

/** True for the bridge's error when the account refuses the model, not for a usage limit. */
export function isAccessRefusal(message: unknown): boolean {
	return typeof message === "string" && /requires usage credits/i.test(message);
}

/** policy/model-fallback.tsv: model<TAB>fallback per line; "#" lines are comments. */
export function parseFallbacks(text: string): Map<string, string> {
	const table = new Map<string, string>();
	for (const line of text.split("\n")) {
		if (!line.trim() || line.startsWith("#")) continue;
		const [from, to] = line.split("\t").map((x) => x.trim());
		if (from && to) table.set(from, to);
	}
	return table;
}

/** The next model down the chain that this request has not tried yet. */
export function nextModel(model: string, table: Map<string, string>, tried: Set<string>): string | undefined {
	const next = table.get(model);
	return next && !tried.has(next) ? next : undefined;
}

/** Runs the shim's decision for one request. Exit 78 (no account) becomes an error with its
 *  reason; exit 79 (no account can run the model) carries code 79. */
function decide(kit: string, account: string | undefined, model: string): Promise<Decision> {
	const args = [join(kit, "bin", "claude-for-pi"), "--print-dir", "--record-pid", String(process.pid), "--model", model];
	if (account) args.push("--account", account);
	return new Promise((resolve, reject) => {
		execFile("bash", args, { cwd: process.cwd(), env: process.env, timeout: 15_000, encoding: "utf8" }, (err, stdout, stderr) => {
			if (err) return reject(Object.assign(new Error(String(stderr || err.message).trim()), { code: (err as any).code }));
			try { resolve(parseDecision(stdout)); } catch (e) { reject(e); }
		});
	});
}

/** Records that the account in this folder refuses the model (lib/model-access.sh). */
function deny(kit: string, dir: string, model: string): Promise<void> {
	const script = `. "${kit}/lib/accounts.sh"; . "${kit}/lib/model-access.sh"; a="$(acct_name_of_dir "$1")" && access_deny "$a" "$2"`;
	return new Promise((resolve, reject) => {
		execFile("bash", ["-c", script, "deny", dir, model], { env: process.env, timeout: 5000 }, (err) =>
			err ? reject(new Error(`could not record that ${dir} refuses ${model}`)) : resolve());
	});
}

type Modules = { models: any[]; ai: any };

/** The bridge's model list, from the installed copy (the core set's fork, or npm). */
async function loadModules(agentDir: string): Promise<Modules> {
	const dirs = [join(agentDir, "git", "github.com", "voiji", "pi-claude-bridge"), join(agentDir, "npm", "node_modules", "pi-claude-bridge")];
	const dir = dirs.find((d) => existsSync(join(d, "src", "models.ts")));
	if (!dir) throw new Error(`pi-claude-bridge is not installed under ${agentDir}`);
	const ai = await import("@earendil-works/pi-ai");
	const { buildModels } = await import(pathToFileURL(join(dir, "src", "models.ts")).href);
	return { models: buildModels(ai.getModels("anthropic")), ai };
}

function errorOutput(model: any, message: string) {
	return {
		role: "assistant",
		content: [],
		api: model.api,
		provider: model.provider,
		model: model.id,
		usage: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0, cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0 } },
		stopReason: "error",
		errorMessage: message,
		timestamp: Date.now(),
	};
}

export default async function (pi: any) {
	const kit = join(dirname(realpathSync(fileURLToPath(import.meta.url))), "..");
	let facts: { agentDir: string; accounts: string[] };
	try {
		facts = kitFacts(kit);
	} catch (e) {
		console.error(`claude-acct: no account list (${String((e as Error).message).split("\n")[0]}); provider not registered`);
		return;
	}
	if (!facts.agentDir || !facts.accounts.length) {
		console.error("claude-acct: no ~/.claude-<name> account folders; provider not registered");
		return;
	}
	let mod: Modules;
	try {
		// Tests replace the loader: plain node cannot resolve pi's own packages.
		mod = await ((globalThis as any).__claudeAcctLoad ?? loadModules)(facts.agentDir);
	} catch (e) {
		console.error(`claude-acct: ${(e as Error).message}; provider not registered`);
		return;
	}
	const decideFn: (account: string | undefined, model: string) => Promise<Decision> =
		(globalThis as any).__claudeAcctDecide ?? ((a, m) => decide(kit, a, m));
	const denyFn: (dir: string, model: string) => Promise<void> = (globalThis as any).__claudeAcctDeny ?? ((d, m) => deny(kit, d, m));
	let fallbacks = new Map<string, string>();
	try {
		fallbacks = parseFallbacks(readFileSync(join(kit, "policy", "model-fallback.tsv"), "utf8"));
	} catch (e) {
		console.error(`claude-acct: no model fallback table (${(e as Error).message}); fallback is off`);
	}
	let registry: any;
	// One decision per user turn and session. Within a turn the bridge hands tool
	// results to the Claude Code process already running, whatever the env says, so
	// a new decision could only make limitswap record an account that is not in use.
	const turnDecision = new Map<string, Decision>();
	// The model a request settled on, per user turn: tool-result requests in the same turn
	// start there, not at the model that every account refused a moment ago.
	const turnModel = new Map<string, string>();
	pi.on("session_start", (_event: any, ctx: any) => {
		registry = ctx?.modelRegistry ?? registry;
	});

	// The bridge's events name the bare model and its own provider; pass them on as
	// claude-acct and the full <account>/<model> id, so pi (session, cost, the model a
	// resumed session restores) and T3 (executedModel) see the model the session asked
	// for. The api stays claude-bridge: the fork keeps Claude Code's signed thinking on
	// messages with that api (isBridgeOutput in its src/convert.ts).
	const streamSimple = (model: any, context: any, options: any) => {
		const out = mod.ai.createAssistantMessageEventStream();
		const fail = (message: string) => {
			out.push({ type: "error", reason: "error", error: errorOutput(model, `claude-acct: ${message}`) });
		};
		// One attempt on one account and model. The bridge's "start" events are held until
		// the first real output, so a refusal that comes before any output can be retried
		// without the caller seeing a second start.
		const attempt = async (physical: any, d: Decision, label: string, context: any, options: any): Promise<boolean> => {
			const inner = registry.streamSimple(physical, context, { ...options, env: requestEnv(d, options?.env) });
			const held: any[] = [];
			let flowing = false;
			for await (const e of inner) {
				for (const k of ["partial", "message", "error"]) {
					if (e?.[k] && typeof e[k] === "object") Object.assign(e[k], { model: label, provider: PROVIDER });
				}
				if (!flowing) {
					if (e?.type === "error" && isAccessRefusal(e.error?.errorMessage)) return false;
					if (e?.type === "start") { held.push(e); continue; }
					flowing = true;
					for (const h of held) out.push(h);
				}
				out.push(e);
			}
			if (!flowing) for (const h of held) out.push(h);
			return true;
		};
		(async () => {
			try {
				const s = splitModel(model.id);
				if (!s || (s.account !== AUTO && !facts.accounts.includes(s.account))) {
					return fail(`model "${model.id}" names no known account (known: ${[AUTO, ...facts.accounts].join(", ")}); use claude-acct/<account>/<model>`);
				}
				if (!registry) return fail("no pi session yet (the model registry arrives with session_start)");
				const sid = options?.sessionId ?? "-";
				const last = context?.messages?.[context.messages.length - 1]?.role;
				const turnKey = `${sid}\u0000${model.id}`;
				if (last === "user") turnModel.delete(turnKey);
				const fallbackOn = process.env.PI_HARNESS_MODEL_FALLBACK !== "off";
				let want = turnModel.get(turnKey) ?? s.model;
				const tried = new Set<string>();
				// Bounded: each pass either denies one more account or steps one model down.
				for (let pass = 0; pass < 2 * (facts.accounts.length + fallbacks.size + 1); pass++) {
					tried.add(want);
					const physical = registry.find(BRIDGE, want);
					if (!physical) return fail(`pi-claude-bridge has no model ${want}`);
					const key = `${sid}\u0000${s.account}\u0000${want}`;
					let d = last === "user" ? undefined : turnDecision.get(key);
					if (!d) {
						try {
							d = await decideFn(s.account === AUTO ? undefined : s.account, want);
						} catch (err) {
							if ((err as any)?.code !== MODEL_UNAVAILABLE) throw err;
							const reason = (err as Error).message;
							const next = fallbackOn ? nextModel(want, fallbacks, tried) : undefined;
							if (!next) return fail(`${reason}; ${fallbackOn ? `no fallback model below ${want}` : "model fallback is off (PI_HARNESS_MODEL_FALLBACK=off)"}`);
							console.error(`claude-acct: ${reason}; falling back to ${next}`);
							want = next;
							continue;
						}
						turnDecision.set(key, d);
					}
					if (await attempt(physical, d, `${s.account}/${want}`, context, options)) {
						if (want !== s.model) turnModel.set(turnKey, want);
						return;
					}
					// The account refused the model before any output: remember it, decide again.
					turnDecision.delete(key);
					await denyFn(d.dir, want);
					console.error(`claude-acct: ${d.dir} refuses ${want}; trying another account`);
				}
				return fail(`gave up on ${model.id}: every account and fallback model refused it`);
			} catch (err) {
				fail((err as Error)?.message ?? String(err));
			} finally {
				out.end();
			}
		})();
		return out;
	};

	pi.registerProvider(PROVIDER, {
		name: "Claude on a chosen account (pi-claude-bridge)",
		// Claude Code authenticates itself; pi only needs a non-empty key.
		apiKey: "claude-code-login",
		api: PROVIDER,
		baseUrl: "claude-acct",
		models: accountModels([AUTO, ...facts.accounts], mod.models),
		streamSimple,
	});

	// The bridge gives bash its Claude Code default timeout (120 s) only under its own
	// provider name; do the same here, also only on the execution copy.
	pi.on("tool_call", (event: any, ctx: any) => {
		if (event?.toolName === "bash" && event.input && event.input.timeout == null && ctx?.model?.provider === PROVIDER
			&& event.input.background !== true) {
			event.input.timeout = 120;
		}
	});
}
