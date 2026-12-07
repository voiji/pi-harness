// Runs existing Claude Code hook commands on pi's tool events, so hooks written
// for Claude Code work unchanged in pi. The bridge feeds each hook a
// Claude-Code-shaped JSON payload on stdin and interprets exit code / stdout.
// Also: rtk-style updatedInput rewrites, the UserPromptSubmit hook, and the SessionStart /
// PreCompact / SubagentStart lifecycle hooks (their additionalContext is injected on the next turn).
// The table is policy/cc-hooks.tsv (override: PI_HARNESS_CC_HOOKS_TABLE).
// A hook that fails, times out, or prints garbage is ignored: it never wedges a call.
// The one exception is a PreToolUse row marked `closed` (scope `all,closed`): when its
// hook times out, cannot start, or exits with a code other than 0 or 2, the call is blocked,
// as Claude Code does for PreToolUse. Exit 0 with any stdout still passes.
//
// PI_HARNESS_CC_HOOKS=off disables it. PI_HARNESS_CC_HOOKS_STOP_MAX (default 3) caps the
// consecutive continuations that Stop hooks can force in one run.
import { execFileSync, spawn } from "node:child_process";
import { existsSync, readFileSync, realpathSync } from "node:fs";
import { dirname, isAbsolute, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

export const EVENTS = ["PreToolUse", "PostToolUse", "UserPromptSubmit", "SessionStart", "PreCompact", "SubagentStart", "Stop", "env"] as const;
export type HookEvent = (typeof EVENTS)[number];
export type Row = { event: HookEvent; name: string; tools: RegExp; scope: "all" | "child"; closed: boolean; command: string };

/** True when a closed row's hook did not run to a verdict: timeout, spawn failure, or an exit other than 0 and 2. */
export function failedClosed(code: number | null): boolean {
	return code === null || (code !== 0 && code !== 2);
}

export function parseTable(tsv: string): Row[] {
	const rows: Row[] = [];
	for (const l of tsv.split("\n")) {
		if (!l.trim() || l.startsWith("#")) continue;
		const f = l.split("\t");
		if (f.length < 4) continue;
		const [event, tools, scopeField, ...rest] = f;
		if (!(EVENTS as readonly string[]).includes(event)) continue;
		// scope is `all` or `child`, optionally followed by `,closed`; any other flag drops the row.
		const [scope, ...flags] = scopeField.split(",");
		if (scope !== "all" && scope !== "child") continue;
		if (flags.some((x) => x !== "closed")) continue;
		let re: RegExp;
		try {
			re = new RegExp(`^(?:${tools})$`);
		} catch {
			continue;
		}
		rows.push({ event: event as HookEvent, name: tools, tools: re, scope, closed: flags.includes("closed"), command: rest.join("\t").trim() });
	}
	return rows;
}

export function loadTable(): Row[] {
	try {
		const p =
			process.env.PI_HARNESS_CC_HOOKS_TABLE ||
			join(dirname(realpathSync(fileURLToPath(import.meta.url))), "..", "policy", "cc-hooks.tsv");
		return parseTable(readFileSync(p, "utf8"));
	} catch {
		return [];
	}
}

/** The child id from `--actors-id X` / `--actors-id=X`, or undefined in a root session. */
export function parseActorsId(argv: string[]): string | undefined {
	for (let i = 0; i < argv.length; i++) {
		const a = argv[i];
		if (a === "--actors-id") return argv[i + 1] || undefined;
		if (a.startsWith("--actors-id=")) return a.slice("--actors-id=".length) || undefined;
	}
	return undefined;
}

const abs = (p: unknown, cwd: string) => (typeof p === "string" ? (isAbsolute(p) ? p : resolve(cwd, p)) : p);

/** pi tool name + input -> Claude Code tool name + input. */
export function mapTool(name: string, input: any, cwd: string): { tool_name: string; tool_input: Record<string, unknown> } {
	input = input ?? {};
	switch (name) {
		case "bash":
			return { tool_name: "Bash", tool_input: { command: input.command } };
		case "read": {
			const t: Record<string, unknown> = { file_path: abs(input.path, cwd) };
			if (input.offset !== undefined) t.offset = input.offset;
			if (input.limit !== undefined) t.limit = input.limit;
			return { tool_name: "Read", tool_input: t };
		}
		case "write":
			return { tool_name: "Write", tool_input: { file_path: abs(input.path, cwd), content: input.content } };
		case "edit": {
			const e = Array.isArray(input.edits) ? input.edits[0] ?? {} : {};
			return {
				tool_name: "Edit",
				tool_input: { file_path: abs(input.path, cwd), old_string: e.oldText, new_string: e.newText },
			};
		}
		default:
			return { tool_name: name, tool_input: input };
	}
}

/** Claude Code updatedInput -> the pi input fields it maps to; unmappable keys are dropped. */
export function unmapInput(name: string, upd: Record<string, any>, current: any): Record<string, unknown> {
	const o: Record<string, unknown> = {};
	switch (name) {
		case "bash":
			if (typeof upd.command === "string") o.command = upd.command;
			break;
		case "read":
			if (typeof upd.file_path === "string") o.path = upd.file_path;
			if (upd.offset !== undefined) o.offset = upd.offset;
			if (upd.limit !== undefined) o.limit = upd.limit;
			break;
		case "write":
			if (typeof upd.file_path === "string") o.path = upd.file_path;
			if (typeof upd.content === "string") o.content = upd.content;
			break;
		case "edit": {
			if (typeof upd.file_path === "string") o.path = upd.file_path;
			if (typeof upd.old_string === "string" || typeof upd.new_string === "string") {
				const edits = Array.isArray(current?.edits) ? [...current.edits] : [];
				const first = { ...(edits[0] ?? {}) };
				if (typeof upd.old_string === "string") first.oldText = upd.old_string;
				if (typeof upd.new_string === "string") first.newText = upd.new_string;
				edits[0] = first;
				o.edits = edits;
			}
			break;
		}
	}
	return o;
}

export function buildPayload(
	event: string,
	toolName: string,
	input: unknown,
	cwd: string,
	sessionId: string,
	actorsId?: string,
): Record<string, unknown> {
	const p: Record<string, unknown> = { hook_event_name: event, ...mapTool(toolName, input, cwd), cwd, session_id: sessionId };
	if (actorsId) {
		p.agent_id = `pi-${actorsId}`;
		p.agent_type = "pi-child";
	}
	return p;
}

export type Verdict = { message?: string; block?: string; context?: string; updatedInput?: Record<string, unknown> };

/** Interpret a finished hook. Anything unexpected is "no verdict" (fail open). */
export function interpret(event: string, code: number | null, stdout: string, stderr: string): Verdict {
	if ((event === "PreToolUse" || event === "Stop" || event === "UserPromptSubmit") && code === 2) return { block: stderr.trim() || "blocked by hook" };
	if (code !== 0) return {};
	let top: any;
	try {
		top = JSON.parse(stdout);
	} catch {
		// UserPromptSubmit, as in Claude Code: plain stdout on exit 0 is context for the model.
		if (event === "UserPromptSubmit" && stdout.trim()) return { context: stdout.trim() };
		return {};
	}
	if (event === "UserPromptSubmit" && top?.decision === "block") return { block: typeof top.reason === "string" && top.reason ? top.reason : "blocked by hook" };
	// Stop speaks top-level: {decision:"block", reason} asks for a continuation, {systemMessage} is for the user.
	if (event === "Stop" && top && typeof top === "object") {
		if (top.decision === "block") return { block: typeof top.reason === "string" && top.reason ? top.reason : "blocked by hook" };
		if (typeof top.systemMessage === "string" && top.systemMessage) return { message: top.systemMessage };
		return {};
	}
	const hso = top?.hookSpecificOutput;
	if (!hso || typeof hso !== "object") return {};
	const v: Verdict = {};
	if (event === "PreToolUse" && hso.permissionDecision === "deny") {
		v.block = typeof hso.permissionDecisionReason === "string" && hso.permissionDecisionReason ? hso.permissionDecisionReason : "denied by hook";
		return v;
	}
	// pi has no approval prompt to hand "ask" to (and a child has no user), so ask blocks with its reason.
	if (event === "PreToolUse" && hso.permissionDecision === "ask") {
		v.block = `needs approval: ${typeof hso.permissionDecisionReason === "string" && hso.permissionDecisionReason ? hso.permissionDecisionReason : "asked by hook"}`;
		return v;
	}
	if (event === "PreToolUse" && hso.updatedInput && typeof hso.updatedInput === "object" && !Array.isArray(hso.updatedInput)) v.updatedInput = hso.updatedInput;
	if (typeof hso.additionalContext === "string" && hso.additionalContext) v.context = hso.additionalContext;
	return v;
}

/**
 * `env` rows export NAME=value into process.env when the value (shell-expanded)
 * names an existing path and NAME is not already set. Returns the names left unset.
 */
export function applyEnv(rows: Row[], env: NodeJS.ProcessEnv = process.env): Set<string> {
	const unset = new Set<string>();
	for (const r of rows) {
		if (r.event !== "env") continue;
		if (env[r.name]) continue;
		let v = "";
		try {
			v = execFileSync("sh", ["-c", `printf %s "${r.command}"`], { env, encoding: "utf8", timeout: 2000 }).trim();
		} catch {}
		if (v && existsSync(v)) env[r.name] = v;
		else unset.add(r.name);
	}
	return unset;
}

/** Drop rows whose command refers to an env-row variable that stayed unset. */
export function dropUnresolved(rows: Row[], unset: Set<string>): Row[] {
	return rows.filter((r) => r.event === "env" || ![...unset].some((n) => new RegExp(`\\$\\{?${n}\\b`).test(r.command)));
}

export function runHook(command: string, payload: unknown, timeoutMs: number, cwd: string): Promise<{ code: number | null; stdout: string; stderr: string }> {
	return new Promise((done) => {
		let out = "";
		let err = "";
		let settled = false;
		const finish = (code: number | null) => {
			if (settled) return;
			settled = true;
			clearTimeout(timer);
			done({ code, stdout: out, stderr: err });
		};
		let child;
		try {
			child = spawn("sh", ["-c", command], { cwd, stdio: ["pipe", "pipe", "pipe"], detached: true });
		} catch {
			return done({ code: null, stdout: "", stderr: "" });
		}
		const timer = setTimeout(() => {
			try {
				process.kill(-child.pid!, "SIGKILL");
			} catch {
				child.kill("SIGKILL");
			}
			finish(null);
		}, timeoutMs);
		child.stdout.on("data", (d) => (out += d));
		child.stderr.on("data", (d) => (err += d));
		child.on("error", () => finish(null));
		child.on("close", (c) => finish(c));
		child.stdin.on("error", () => {});
		child.stdin.end(JSON.stringify(payload));
	});
}

const STASH_MAX = 256;

export default function (pi: { on: (event: string, handler: (event: any, ctx?: any) => unknown) => void }) {
	if (process.env.PI_HARNESS_CC_HOOKS === "off") return;
	const all = loadTable();
	const rows = dropUnresolved(all, applyEnv(all));
	if (!rows.some((r) => r.event !== "env")) return;
	const actorsId = parseActorsId(process.argv);
	const preMs = Number(process.env.PI_HARNESS_CC_HOOKS_PRE_MS) || 10_000;
	const postMs = Number(process.env.PI_HARNESS_CC_HOOKS_POST_MS) || 20_000;
	const stash = new Map<string, string[]>();
	const keep = (id: string, text: string) => {
		const a = stash.get(id) ?? [];
		a.push(text);
		stash.delete(id);
		stash.set(id, a);
		while (stash.size > STASH_MAX) stash.delete(stash.keys().next().value as string);
	};

	const select = (event: string, tool?: string) =>
		rows.filter((r) => r.event === event && (tool === undefined || r.tools.test(tool)) && (r.scope === "all" || actorsId));
	const stopMs = Number(process.env.PI_HARNESS_CC_HOOKS_STOP_MS) || 15_000;
	const lifeMs = Number(process.env.PI_HARNESS_CC_HOOKS_PRE_MS) || 10_000;
	const pending: string[] = [];
	let subagentStarted = false;

	// Session-level events carry no tool and no transcript_path (pi's session file is not a Claude Code transcript).
	const runLifecycle = async (event: HookEvent, ctx: any, extra: Record<string, unknown> = {}) => {
		const cwd = ctx?.cwd ?? process.cwd();
		for (const row of select(event)) {
			const payload: Record<string, unknown> = { hook_event_name: event, cwd, session_id: sessionOf(ctx), ...extra };
			if (actorsId) {
				payload.agent_id = `pi-${actorsId}`;
				payload.agent_type = "pi-child";
			}
			const r = await runHook(row.command, payload, lifeMs, cwd);
			const v = interpret(event, r.code, r.stdout, r.stderr);
			if (v.context && event !== "PreCompact") pending.push(v.context);
		}
	};

	const sessionOf = (ctx: any) => process.env.PI_SESSION_ID || ctx?.sessionManager?.getSessionId?.() || "pi";

	pi.on("tool_call", async (event, ctx) => {
		const cwd = ctx?.cwd ?? process.cwd();
		let rewrite: Record<string, unknown> | undefined;
		for (const row of select("PreToolUse", event.toolName)) {
			const payload = buildPayload("PreToolUse", event.toolName, event.input, cwd, sessionOf(ctx), actorsId);
			const r = await runHook(row.command, payload, preMs, cwd);
			if (row.closed && failedClosed(r.code)) {
				const why = r.code === null ? "did not finish" : `exited ${r.code}`;
				return { block: true, reason: `cc-hooks: the PreToolUse hook \`${row.command}\` ${why}, and its row fails closed, so this call is blocked.` };
			}
			const v = interpret("PreToolUse", r.code, r.stdout, r.stderr);
			if (v.block) return { block: true, reason: v.block };
			if (v.context && event.toolCallId) keep(event.toolCallId, v.context);
			if (v.updatedInput) rewrite = v.updatedInput;
		}
		// Every hook saw the original input; the last rewrite is applied once none blocked.
		if (rewrite && event.input && typeof event.input === "object") {
			const next = unmapInput(event.toolName, rewrite, event.input);
			for (const [k, val] of Object.entries(next)) event.input[k] = val;
		}
		return undefined;
	});

	pi.on("session_start", async (event, ctx) => {
		const r = event?.reason;
		await runLifecycle("SessionStart", ctx, { source: r === "resume" || r === "fork" ? r : "startup" });
	});
	pi.on("session_before_compact", async (event, ctx) => {
		await runLifecycle("PreCompact", ctx, { trigger: event?.reason === "manual" ? "manual" : "auto" });
		return undefined;
	});
	pi.on("session_compact", async (_event, ctx) => {
		await runLifecycle("SessionStart", ctx, { source: "compact" });
	});
	// Stop: pi's agent_before_settle is the last point that can request one more run.
	// A block's reason is queued as a message and the run continues. Every settle after a
	// continuation sends stop_hook_active (as Claude Code does). After stopMax consecutive
	// continuations a block no longer continues: the turn ends and the user is told, as Claude
	// Code overrides its Stop hooks after a fixed count. A settle that passes, or a new prompt,
	// resets the count.
	const stopMax = Math.max(1, Number(process.env.PI_HARNESS_CC_HOOKS_STOP_MAX) || 3);
	let stopRounds = 0;
	pi.on("agent_before_settle", async (event, ctx) => {
		const active = stopRounds > 0;
		const cwd = ctx?.cwd ?? process.cwd();
		for (const row of select("Stop")) {
			const payload: Record<string, unknown> = { hook_event_name: "Stop", cwd, session_id: sessionOf(ctx), stop_hook_active: active };
			if (actorsId) {
				payload.agent_id = `pi-${actorsId}`;
				payload.agent_type = "pi-child";
			}
			const r = await runHook(row.command, payload, stopMs, cwd);
			const v = interpret("Stop", r.code, r.stdout, r.stderr);
			if (v.message) {
				try {
					ctx?.ui?.notify?.(v.message, "info");
				} catch {}
			}
			if (v.block) {
				if (stopRounds >= stopMax) {
					stopRounds = 0;
					try {
						ctx?.ui?.notify?.(`cc-hooks: a Stop hook still blocks after ${stopMax} continuations; the cap ended the turn. Last reason: ${v.block}`, "warning");
					} catch {}
					return undefined;
				}
				stopRounds++;
				return {
					entries: [...(event?.entries ?? []), { type: "custom_message", customType: "cc-hooks", content: v.block, display: true }],
					continue: true,
				};
			}
		}
		stopRounds = 0;
		return undefined;
	});

	// UserPromptSubmit runs on prompts a person typed (interactive) and on tasks sent over RPC,
	// which is how pi-actors hands a child its work. A block drops only a typed prompt and tells
	// the user why; an RPC task is never dropped, because nobody would see why it vanished.
	// Prompts sent by extensions (sendUserMessage) run no hook. Context goes out with the
	// next before_agent_start, like the lifecycle hooks.
	pi.on("input", async (event, ctx) => {
		const source = event?.source;
		if (source === "extension") return { action: "continue" };
		const cwd = ctx?.cwd ?? process.cwd();
		for (const row of select("UserPromptSubmit")) {
			const payload: Record<string, unknown> = { hook_event_name: "UserPromptSubmit", prompt: event?.text ?? "", cwd, session_id: sessionOf(ctx) };
			if (actorsId) {
				payload.agent_id = `pi-${actorsId}`;
				payload.agent_type = "pi-child";
			}
			const r = await runHook(row.command, payload, lifeMs, cwd);
			const v = interpret("UserPromptSubmit", r.code, r.stdout, r.stderr);
			if (v.block && source === "interactive") {
				try {
					ctx?.ui?.notify?.(v.block, "warning");
				} catch {}
				return { action: "handled" };
			}
			if (v.context) pending.push(v.context);
		}
		return { action: "continue" };
	});

	pi.on("before_agent_start", async (_event, ctx) => {
		stopRounds = 0;
		if (actorsId && !subagentStarted) {
			subagentStarted = true;
			await runLifecycle("SubagentStart", ctx);
		}
		if (!pending.length) return undefined;
		const content = pending.splice(0).join("\n\n");
		return { message: { customType: "cc-hooks", content, display: false } };
	});

	pi.on("tool_result", async (event, ctx) => {
		const cwd = ctx?.cwd ?? process.cwd();
		const extra: string[] = event.toolCallId ? stash.get(event.toolCallId) ?? [] : [];
		if (event.toolCallId) stash.delete(event.toolCallId);
		if (!event.isError) {
			for (const row of select("PostToolUse", event.toolName)) {
				const payload = buildPayload("PostToolUse", event.toolName, event.input, cwd, sessionOf(ctx), actorsId);
				const r = await runHook(row.command, payload, postMs, cwd);
				const v = interpret("PostToolUse", r.code, r.stdout, r.stderr);
				if (v.context) extra.push(v.context);
			}
		}
		if (!extra.length) return undefined;
		// Returning content alone would drop structuredContent; the appended text does not change it.
		return {
			content: [...(event.content ?? []), ...extra.map((text) => ({ type: "text", text }))],
			structuredContent: event.structuredContent,
		};
	});
}
