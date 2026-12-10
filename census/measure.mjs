#!/usr/bin/env node
// Read-only census of pi session files. Prints one table per project (header cwd).
// Usage: node census/measure.mjs [sessionsDir]
//
// Inputs, all read-only:
// - main sessions: sessionsDir, default ~/.pi/agent/sessions
// - child sessions of pi-actors: ~/.pi/agent/actors/trees/*/sessions
// - transport route log: $PI_CLAUDE_SDK_DEBUG, default ~/.pi/agent/claude-sdk-routes.log
//
// Definitions used by the counts:
// - A "turn" is one assistant message.
// - A "read" is a successful `read` tool call, keyed by its `arguments.path`
//   resolved against the session cwd. Result details are never used (pi-pretty
//   owns that shape). Reads through `bash` count only via bashReadPaths().
// - "Before" means on the ancestor chain of the entry (parentId walk), so a
//   read on an abandoned branch does not count.

import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { join, resolve } from "node:path";

const RE_READ_WINDOW_TURNS = 5;
const COLD_TURN_MIN_PROMPT = 20_000; // tokens; smaller prompts are not worth caching
const COLD_TURN_MAX_SHARE = 0.5;
const sessionsDir = process.argv[2] ?? join(homedir(), ".pi/agent/sessions");
const actorsDir = join(homedir(), ".pi/agent/actors/trees");
const routeLog = process.env.PI_CLAUDE_SDK_DEBUG || join(homedir(), ".pi/agent/claude-sdk-routes.log");

// Paths that one bash command reads, resolved against cwd. Return [] for none.
// The answer moves the "write with no read" count, because most file reads on
// this machine go through bash, not `read`.
// TODO(user): decide which bash commands count as a read of a file.
// eslint-disable-next-line no-unused-vars
function bashReadPaths(command, cwd) {
  return [];
}

const FAIL_BUCKETS = [
  ["guard: no read", /Edit without read/i],
  ["guard: modified since read/write", /modified since/i],
  ["guard: out of range", /out of range|outside the ranges/i],
  ["schema validation", /Validation failed for tool/],
  ["text not found", /could not find|not found in|no match/i],
];

function failBucket(text) {
  for (const [name, re] of FAIL_BUCKETS) if (re.test(text)) return name;
  return `other: ${text.replace(/\s+/g, " ").slice(0, 50)}`;
}

function resultText(msg) {
  if (typeof msg.content === "string") return msg.content;
  if (Array.isArray(msg.content)) return msg.content.map((c) => c.text ?? "").join("");
  return "";
}

function listSessionFiles(dir) {
  const out = [];
  for (const name of readdirSync(dir)) {
    const p = join(dir, name);
    if (statSync(p).isDirectory()) out.push(...listSessionFiles(p));
    else if (name.endsWith(".jsonl")) out.push(p);
  }
  return out;
}

function parseSession(file) {
  let header = null;
  const entries = [];
  for (const line of readFileSync(file, "utf8").split("\n")) {
    if (!line.trim()) continue;
    let e;
    try {
      e = JSON.parse(line);
    } catch {
      continue;
    }
    if (e.type === "session") header = e;
    else if (e.id) entries.push(e);
  }
  return { header, entries };
}

function newStats() {
  return {
    sessions: 0,
    childSessions: 0,
    turns: 0,
    promptTokens: 0, // input + cacheRead + cacheWrite over all turns
    cacheReadTokens: 0,
    largeTurns: 0,
    coldTurns: 0,
    editCalls: 0,
    writeCalls: 0,
    failed: {}, // `${tool}: ${bucket}` -> count
    compactions: {}, // label -> count
    readsBeforeCompaction: 0,
    reReads: 0,
    writesOk: 0,
    writeAfterRead: 0,
    writeTouchedNotRead: 0,
    writeFirstTouch: 0,
    blindCalls: {}, // tools that may read or write files we cannot see
  };
}

function inc(obj, key, n = 1) {
  obj[key] = (obj[key] ?? 0) + n;
}

// Per entry: the file operations it carries, in order.
// op = { kind: "read" | "write" | "edit", path, ok }
function fileOps(entry, cwd, results) {
  const m = entry.type === "message" ? entry.message : null;
  if (!m || m.role !== "assistant" || !Array.isArray(m.content)) return [];
  const ops = [];
  for (const b of m.content) {
    if (b.type !== "toolCall") continue;
    const res = results.get(b.id);
    const ok = res ? !res.isError : false;
    const args = b.arguments ?? {};
    if (["read", "write", "edit"].includes(b.name) && typeof args.path === "string") {
      ops.push({ kind: b.name, path: resolve(cwd, args.path), ok, callId: b.id });
    } else if (b.name === "bash" && typeof args.command === "string" && ok) {
      for (const p of bashReadPaths(args.command, cwd)) ops.push({ kind: "read", path: p, ok });
    }
  }
  return ops;
}

function measureSession(file, stats, isChild) {
  const { header, entries } = parseSession(file);
  const cwd = header?.cwd ?? "/";
  stats.sessions++;
  if (isChild) stats.childSessions++;

  const byId = new Map(entries.map((e) => [e.id, e]));
  const children = new Map();
  for (const e of entries) {
    if (!children.has(e.parentId)) children.set(e.parentId, []);
    children.get(e.parentId).push(e);
  }
  const results = new Map();
  for (const e of entries) {
    if (e.type === "message" && e.message.role === "toolResult") results.set(e.message.toolCallId, e.message);
  }
  const ops = new Map(entries.map((e) => [e.id, fileOps(e, cwd, results)]));

  const ancestors = function* (e) {
    for (let p = byId.get(e.parentId); p; p = byId.get(p.parentId)) yield p;
  };

  for (const e of entries) {
    const m = e.type === "message" ? e.message : null;
    if (m?.role === "assistant") {
      stats.turns++;
      const u = m.usage ?? {};
      const prompt = (u.input ?? 0) + (u.cacheRead ?? 0) + (u.cacheWrite ?? 0);
      stats.promptTokens += prompt;
      stats.cacheReadTokens += u.cacheRead ?? 0;
      if (prompt >= COLD_TURN_MIN_PROMPT) {
        stats.largeTurns++;
        if ((u.cacheRead ?? 0) / prompt < COLD_TURN_MAX_SHARE) stats.coldTurns++;
      }
      for (const b of Array.isArray(m.content) ? m.content : []) {
        if (b.type === "toolCall" && ["codemode", "spawn"].includes(b.name)) inc(stats.blindCalls, b.name);
      }
    }
    if (m?.role === "toolResult" && ["edit", "write"].includes(m.toolName)) {
      inc(stats, m.toolName === "edit" ? "editCalls" : "writeCalls");
      if (m.isError) inc(stats.failed, `${m.toolName}: ${failBucket(resultText(m))}`);
    }

    if (e.type === "compaction") {
      // No reason field is persisted (manual/threshold/overflow exists only on the hook event).
      inc(stats.compactions, e.fromHook ? "fromHook (reason not recorded)" : "pi (reason not recorded)");
      const before = new Set();
      for (const a of ancestors(e)) for (const op of ops.get(a.id)) if (op.kind === "read" && op.ok) before.add(op.path);
      stats.readsBeforeCompaction += before.size;
      // Walk forward on every branch, up to the turn window. Count distinct re-read paths.
      const reRead = new Set();
      const walk = (node, turns) => {
        for (const c of children.get(node.id) ?? []) {
          const t = c.type === "message" && c.message.role === "assistant" ? turns + 1 : turns;
          if (t > RE_READ_WINDOW_TURNS) continue;
          for (const op of ops.get(c.id)) if (op.kind === "read" && before.has(op.path)) reRead.add(op.path);
          walk(c, t);
        }
      };
      walk(e, 0);
      stats.reReads += reRead.size;
    }

    for (const op of ops.get(e.id)) {
      if (op.kind !== "write" || !op.ok) continue;
      stats.writesOk++;
      // Earlier ops in the same message count too, so check them first.
      const same = ops.get(e.id);
      const prior = [...same.slice(0, same.indexOf(op)).reverse()];
      for (const a of ancestors(e)) prior.push(...[...ops.get(a.id)].reverse());
      const hits = prior.filter((p) => p.path === op.path && p.ok);
      if (hits.some((p) => p.kind === "read")) stats.writeAfterRead++;
      else if (hits.length) stats.writeTouchedNotRead++;
      else stats.writeFirstTouch++;
    }
  }
}

function printTable(title, rows) {
  const w = Math.max(...rows.map(([k]) => k.length));
  console.log(`\n${title}`);
  console.log("-".repeat(Math.min(title.length, 100)));
  for (const [k, v] of rows) console.log(`  ${k.padEnd(w)}  ${v}`);
}

function report(cwd, s) {
  const rows = [
    ["sessions", `${s.sessions} (${s.childSessions} pi-actors children)`],
    ["turns (assistant messages)", s.turns],
    ["cache-read share of prompt tokens", s.promptTokens ? `${((100 * s.cacheReadTokens) / s.promptTokens).toFixed(1)}%` : "n/a"],
    [`cold turns (prompt >= ${COLD_TURN_MIN_PROMPT / 1000}k, cache share < ${COLD_TURN_MAX_SHARE * 100}%)`, `${s.coldTurns} of ${s.largeTurns} large turns`],
    ["edit calls", s.editCalls],
    ["write calls", s.writeCalls],
  ];
  for (const [k, v] of Object.entries(s.failed).sort((a, b) => b[1] - a[1])) rows.push([`  failed ${k}`, v]);
  const nComp = Object.values(s.compactions).reduce((a, b) => a + b, 0);
  rows.push(["compactions", nComp]);
  for (const [k, v] of Object.entries(s.compactions)) rows.push([`  ${k}`, v]);
  if (nComp) {
    rows.push([
      `re-read within ${RE_READ_WINDOW_TURNS} turns after compaction`,
      `${s.reReads} of ${s.readsBeforeCompaction} paths read before`,
    ]);
  }
  rows.push(["successful writes", s.writesOk]);
  rows.push(["  path read earlier", s.writeAfterRead]);
  rows.push(["  path written/edited earlier, never read", s.writeTouchedNotRead]);
  rows.push(["  first touch of path (new file or blind overwrite)", s.writeFirstTouch]);
  for (const [k, v] of Object.entries(s.blindCalls)) rows.push([`blind spot: ${k} calls`, v]);
  printTable(cwd, rows);
}

const perProject = new Map();
const total = newStats();
const totalChildren = newStats();
const sources = [
  ...listSessionFiles(sessionsDir).map((f) => [f, false]),
  ...(existsSync(actorsDir) ? listSessionFiles(actorsDir).map((f) => [f, true]) : []),
];
for (const [file, isChild] of sources) {
  const cwd = parseSession(file).header?.cwd ?? "(no header)";
  if (!perProject.has(cwd)) perProject.set(cwd, newStats());
  measureSession(file, perProject.get(cwd), isChild);
  measureSession(file, isChild ? totalChildren : total, isChild);
}

console.log(`pi session census: ${sessionsDir}`);
console.log("A turn is one assistant message. Read every count next to its denominator.");
const active = (s) => s.editCalls + s.writeCalls + Object.keys(s.compactions).length > 0;
const shown = [...perProject].filter(([, s]) => active(s)).sort((a, b) => b[1].turns - a[1].turns);
for (const [cwd, s] of shown) report(cwd, s);
console.log(`\n(${perProject.size - shown.length} projects with no edit, write, or compaction are not shown.)`);
report("ALL PROJECTS, main sessions", total);
report("ALL PROJECTS, pi-actors children", totalChildren);

// Transport routes of pi-claude-subscription. Only "live" reuses the running Claude Code process.
if (existsSync(routeLog)) {
  const routes = {};
  let first = null;
  let last = null;
  for (const line of readFileSync(routeLog, "utf8").split("\n")) {
    const m = line.match(/^(\S+) route=(\w+)/);
    if (!m) continue;
    first ??= m[1];
    last = m[1];
    inc(routes, m[2]);
  }
  const n = Object.values(routes).reduce((a, b) => a + b, 0);
  const rows = Object.entries(routes)
    .sort((a, b) => b[1] - a[1])
    .map(([k, v]) => [k, `${v} (${((100 * v) / n).toFixed(1)}%)`]);
  printTable(`transport routes: ${routeLog}${n ? ` (${first} .. ${last})` : ""}`, rows.length ? rows : [["no route lines yet", 0]]);
} else {
  console.log(`\nNo route log at ${routeLog}. Set PI_CLAUDE_SDK_DEBUG to that path before you start pi.`);
}
