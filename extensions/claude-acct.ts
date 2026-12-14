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
// The model name is the one value that reaches every pi-actors child, pane or background,
// and that a spawn can set per child. The account list comes from lib/accounts.sh in one
// bash call, so the ~/.claude-<name> rule stays in one place too.
import { execFile, execFileSync } from "node:child_process";
import { existsSync, realpathSync } from "node:fs";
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

/** Runs the shim's decision for one request. Exit 78 (no account) becomes an error with its reason. */
function decide(kit: string, account: string | undefined): Promise<Decision> {
	const args = [join(kit, "bin", "claude-for-pi"), "--print-dir", "--record-pid", String(process.pid)];
	if (account) args.push("--account", account);
	return new Promise((resolve, reject) => {
		execFile("bash", args, { cwd: process.cwd(), env: process.env, timeout: 15_000, encoding: "utf8" }, (err, stdout, stderr) => {
			if (err) return reject(new Error(String(stderr || err.message).trim()));
			try { resolve(parseDecision(stdout)); } catch (e) { reject(e); }
		});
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
	const decideFn: (account: string | undefined) => Promise<Decision> = (globalThis as any).__claudeAcctDecide ?? ((a) => decide(kit, a));
	let registry: any;
	// One decision per user turn and session. Within a turn the bridge hands tool
	// results to the Claude Code process already running, whatever the env says, so
	// a new decision could only make limitswap record an account that is not in use.
	const turnDecision = new Map<string, Decision>();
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
		(async () => {
			try {
				const s = splitModel(model.id);
				if (!s || (s.account !== AUTO && !facts.accounts.includes(s.account))) {
					return fail(`model "${model.id}" names no known account (known: ${[AUTO, ...facts.accounts].join(", ")}); use claude-acct/<account>/<model>`);
				}
				if (!registry) return fail("no pi session yet (the model registry arrives with session_start)");
				const physical = registry.find(BRIDGE, s.model);
				if (!physical) return fail(`pi-claude-bridge has no model ${s.model}`);
				const key = `${options?.sessionId ?? "-"}\u0000${s.account}`;
				const last = context?.messages?.[context.messages.length - 1]?.role;
				let d = last === "user" ? undefined : turnDecision.get(key);
				if (!d) {
					d = await decideFn(s.account === AUTO ? undefined : s.account);
					turnDecision.set(key, d);
				}
				const inner = registry.streamSimple(physical, context, { ...options, env: requestEnv(d, options?.env) });
				for await (const e of inner) {
					for (const k of ["partial", "message", "error"]) {
						if (e?.[k] && typeof e[k] === "object") Object.assign(e[k], { model: model.id, provider: PROVIDER });
					}
					out.push(e);
				}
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
