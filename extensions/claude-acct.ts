// claude-acct: Claude models on a chosen account, named claude-acct/<account>/<model>.
//
// One ClaudeSdkProvider (from pi-claude-subscription) per account. Each starts claude
// through a link named claude-for-pi@<account>, and bin/claude-for-pi reads the account
// from that name (a fixed account: only a lane pin can contradict it, and limitswap only
// records it). The model name is the one value that reaches every pi-actors child, pane
// or background, and that a spawn can set per child.
//
// The account list and the agent folder come from lib/accounts.sh in one bash call, so
// the ~/.claude-<name> rule stays in one place. pi-claude-subscription is loaded from the
// agent folder at startup; pi's loader resolves its @earendil-works imports.
// Spec: limitswap docs/superpowers/specs/2026-12-10-pi-account-models-design.md.
import { execFileSync } from "node:child_process";
import { mkdirSync, realpathSync, rmSync, symlinkSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

export const PROVIDER = "claude-acct";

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

type Modules = { provider: any; models: any; prompt: any; config: any; ai: any };

async function loadModules(agentDir: string): Promise<Modules> {
	const src = join(agentDir, "npm", "node_modules", "pi-claude-subscription", "src");
	const load = (f: string) => import(pathToFileURL(join(src, f)).href);
	return {
		provider: await load("provider.ts"),
		models: await load("models.ts"),
		prompt: await load("prompt.ts"),
		config: await load("config.ts"),
		ai: await import("@earendil-works/pi-ai"),
	};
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

/** A stream that fails at once, the way ClaudeSdkProvider reports its own errors. */
function failed(ai: any, model: any, message: string) {
	const stream = ai.createAssistantMessageEventStream();
	const output = errorOutput(model, message);
	stream.push({ type: "start", partial: output });
	stream.push({ type: "error", reason: "error", error: output });
	stream.end();
	return stream;
}

/**
 * The account provider streams under the bare model id. Pass its events on
 * with the full <account>/<model> id, so that pi (session, cost) and T3
 * (executedModel) see the model that the session asked for.
 */
function withModelId(ai: any, inner: AsyncIterable<any>, model: any) {
	const out = ai.createAssistantMessageEventStream();
	(async () => {
		try {
			for await (const e of inner) {
				for (const k of ["partial", "message", "error"]) {
					if (e?.[k] && typeof e[k] === "object") e[k].model = model.id;
				}
				out.push(e);
			}
		} catch (err) {
			const output = errorOutput(model, `claude-acct: ${(err as Error)?.message ?? String(err)}`);
			out.push({ type: "error", reason: "error", error: output });
		} finally {
			out.end();
		}
	})();
	return out;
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
		console.error(`claude-acct: cannot load pi-claude-subscription from ${facts.agentDir}/npm/node_modules: ${(e as Error).message}`);
		return;
	}
	const config = mod.config.resolveConfig({ cwd: process.cwd(), agentDir: facts.agentDir, env: process.env });
	const binDir = join(facts.agentDir, "claude-acct", "bin");
	mkdirSync(binDir, { recursive: true });
	const providers = new Map<string, any>();
	for (const a of facts.accounts) {
		const link = join(binDir, `claude-for-pi@${a}`);
		rmSync(link, { force: true });
		symlinkSync(join(kit, "bin", "claude-for-pi"), link);
		providers.set(
			a,
			new mod.provider.ClaudeSdkProvider({
				pathToClaudeCodeExecutable: link,
				...(config.maxSessions ? { maxSessions: config.maxSessions } : {}),
				...(config.idleMinutes ? { idleMs: config.idleMinutes * 60_000 } : {}),
			}),
		);
	}
	const streamSimple = (model: any, context: any, options: any) => {
		const s = splitModel(model.id);
		const p = s && providers.get(s.account);
		if (!s || !p) {
			return failed(mod.ai, model,
				`claude-acct: model "${model.id}" names no known account (known: ${[...providers.keys()].join(", ")}); use claude-acct/<account>/<model>`);
		}
		return withModelId(mod.ai, p.streamSimple({ ...model, id: s.model }, context, options), model);
	};
	pi.registerProvider(PROVIDER, {
		name: "Claude on a chosen account (Agent SDK)",
		// Claude Code authenticates itself; pi only needs a non-empty key.
		apiKey: "claude-code-login",
		api: mod.provider.API,
		baseUrl: "claude-agent-sdk://local",
		models: accountModels(facts.accounts, mod.models.claudeModels()),
		streamSimple,
	});
	// The same Claude preamble that pi-claude-subscription applies for claude-sdk models.
	pi.on("before_agent_start", (event: any, ctx: any) => {
		if (ctx?.model?.provider !== PROVIDER) return;
		mod.prompt.applyClaudePrompt(event, { provider: "claude-sdk" }, config.promptMode ?? "claude");
	});
	const shutdown = () => {
		for (const p of providers.values()) p.shutdown();
	};
	pi.on("session_shutdown", shutdown);
	process.once("exit", shutdown);
}
