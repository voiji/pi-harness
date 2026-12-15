// Refuses a `spawn` that does not name its own model and thinking level.
//
// pi-actors passes --model to a child only when the spawn call carries one;
// without it the child starts on pi's startup default, whatever that happens
// to be (measured: google/gemini-4-argon, which errored, after which the
// parent re-ran the work on its own, most expensive, model). A request in the
// policy text does not stop that; this does. The table it prints is
// policy/spawn-tiers.tsv, the same one lib/dispatch.sh routes lanes by.
//
// Under T3 Code it also steers a top-level session from `spawn` to T3's
// `delegate_task`: a pi-actors child is a separate pi process T3 never sees,
// while a delegate_task child is a T3 thread shown in its side panel. A spawn
// with a `cwd` (a lane in its worktree) stays allowed: delegate_task has none.
// delegate_task is held to the same model and thinking rule as spawn.
//
// PI_HARNESS_SPAWN_GUARD=off disables it.
import { readFileSync, realpathSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

// Two Claude providers: claude-bridge/<model> (pi-claude-bridge, the core set)
// and claude-acct/<account>/<model> (extensions/claude-acct.ts, the same models
// on a chosen account, "auto" to let limitswap pick). The retired claude-sdk/
// provider is gone: a child on it would fail to start.
export const BRIDGE_PROVIDER = "claude-bridge/";
export const ACCT_PROVIDER = "claude-acct/";

/** True for claude-bridge/<model> and claude-acct/<account>/<model>. */
export function isClaudeModel(model: string): boolean {
	if (model.startsWith(BRIDGE_PROVIDER)) return model.length > BRIDGE_PROVIDER.length && !model.slice(BRIDGE_PROVIDER.length).includes("/");
	if (!model.startsWith(ACCT_PROVIDER)) return false;
	const rest = model.slice(ACCT_PROVIDER.length);
	const slash = rest.indexOf("/");
	return slash > 0 && slash < rest.length - 1;
}
export const LEVELS = ["off", "minimal", "low", "medium", "high", "xhigh", "max"];

export type Tier = { tier: string; model: string; thinking: string; when: string };

export function parseTiers(tsv: string): Tier[] {
	return tsv
		.split("\n")
		.filter((l) => l.trim() && !l.startsWith("#"))
		.map((l) => l.split("\t"))
		.filter((f) => f.length >= 5)
		.map(([tier, model, thinking, , when]) => ({ tier, model, thinking, when }));
}

export function loadTiers(): Tier[] {
	try {
		// Installed as a symlink into the agent dir: resolve it to find the kit.
		const here = dirname(realpathSync(fileURLToPath(import.meta.url)));
		return parseTiers(readFileSync(join(here, "..", "policy", "spawn-tiers.tsv"), "utf8"));
	} catch {
		return [];
	}
}

/**
 * A tier's model as the caller can reach it. policy/spawn-tiers.tsv names
 * claude-acct/auto/<model>; a caller on claude-bridge has no claude-acct
 * provider, so it is shown claude-bridge/<model>, the same model.
 */
export function tierModel(model: string, callerProvider?: string): string {
	if (callerProvider !== "claude-bridge" || !model.startsWith(ACCT_PROVIDER)) return model;
	return BRIDGE_PROVIDER + model.slice(model.lastIndexOf("/") + 1);
}

/** The refusal text for a spawn input, or undefined when it may run. */
export function checkSpawn(input: { model?: unknown; thinking?: unknown; resume?: unknown }, tiers: Tier[], callerProvider?: string, tool = "spawn"): string | undefined {
	// A resumed child restarts with the model its session already recorded.
	if (typeof input.resume === "string" && input.resume) return undefined;
	const problems: string[] = [];
	let model = typeof input.model === "string" ? input.model.trim() : "";
	let thinking = typeof input.thinking === "string" ? input.thinking.trim() : "";
	// pi also accepts the level as a `provider/id:level` suffix.
	const colon = model.lastIndexOf(":");
	if (colon > 0 && LEVELS.includes(model.slice(colon + 1))) {
		if (!thinking) thinking = model.slice(colon + 1);
		model = model.slice(0, colon);
	}
	if (!model) problems.push("no `model`: the child would start on pi's startup default, not on a model chosen for its task");
	else if (!isClaudeModel(model)) problems.push(`model "${model}" is not a ${BRIDGE_PROVIDER}<model> or ${ACCT_PROVIDER}<account>/<model> model`);
	if (!thinking) problems.push("no `thinking` level");
	else if (!LEVELS.includes(thinking)) problems.push(`thinking "${thinking}" is not one of ${LEVELS.join(", ")}`);
	if (!problems.length) return undefined;
	const table = tiers.length
		? tiers.map((t) => `  ${tierModel(t.model, callerProvider)}  thinking=${t.thinking}  -- ${t.when}`).join("\n")
		: "  (policy/spawn-tiers.tsv could not be read; see the Spawning section of your instructions)";
	const how = tool === "spawn" ? "Pass both" : "Pass both as target: { model, options: { thinking } }";
	return `${tool} refused: ${problems.join("; ")}. ${how}, chosen for the CHILD's task (not copied from your own model). Use the cheapest row that fits:\n${table}`;
}

export const DELEGATE_TOOLS = ["mcp__t3-code__delegate_task", "mcp__t3_code__delegate_task"];

/** T3's delegate_task input as the spawn fields; undefined when it names a non-pi provider on purpose. */
export function delegateAsSpawn(input: any): { model?: unknown; thinking?: unknown } | undefined {
	const target = input?.target ?? {};
	const pid = typeof target.providerInstanceId === "string" ? target.providerInstanceId : "";
	if (pid && !pid.startsWith("pi")) return undefined;
	const opts = target.options;
	const thinking = Array.isArray(opts) ? opts.find((o: any) => o?.id === "thinking")?.value : opts?.thinking;
	return { model: target.model, thinking };
}

/** The refusal for a spawn under T3, or undefined. Children of pi-actors (--actors-id) have no delegate_task route of their own. */
export function checkT3Spawn(input: { cwd?: unknown; resume?: unknown }, env: NodeJS.ProcessEnv = process.env, argv: string[] = process.argv): string | undefined {
	if (!env.T3_MCP_URL || argv.includes("--actors-id")) return undefined;
	if ((typeof input.resume === "string" && input.resume) || (typeof input.cwd === "string" && input.cwd)) return undefined;
	return "spawn refused: this session runs under T3 Code, which cannot show a pi-actors child. Use mcp__t3-code__delegate_task instead, with the same task and target: { model, options: { thinking } } from the tier table. Keep spawn for a lane that needs its own cwd.";
}

export default function (pi: { on: (event: string, handler: (event: any, ctx?: any) => unknown) => void }) {
	if (process.env.PI_HARNESS_SPAWN_GUARD === "off") return;
	const tiers = loadTiers();
	pi.on("tool_call", (event, ctx) => {
		const provider = ctx?.model?.provider;
		if (DELEGATE_TOOLS.includes(event.toolName)) {
			const asSpawn = delegateAsSpawn(event.input);
			const reason = asSpawn && checkSpawn(asSpawn, tiers, provider, "delegate_task");
			return reason ? { block: true, reason } : undefined;
		}
		if (event.toolName !== "spawn") return undefined;
		const reason = checkSpawn(event.input ?? {}, tiers, provider) ?? checkT3Spawn(event.input ?? {});
		return reason ? { block: true, reason } : undefined;
	});
}
