#!/usr/bin/env bash
# extensions/cc-hooks.ts: table parser, payload mapping, result interpretation
# and the registered handlers, driven with stub hook scripts through
# PI_HARNESS_CC_HOOKS_TABLE under node's own TypeScript stripping. The live half
# (pi really calling the handlers) is checked by hand, not here.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
FIX="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT

mk() { printf '%s\n' "$2" > "$FIX/$1"; chmod +x "$FIX/$1"; }
mk exit2.sh   '#!/bin/sh
cat >/dev/null; echo "owed: stop" >&2; exit 2'
mk deny.sh    '#!/bin/sh
cat >/dev/null; echo "{\"hookSpecificOutput\":{\"permissionDecision\":\"deny\",\"permissionDecisionReason\":\"nope-deny\"}}"'
mk ctx.sh     '#!/bin/sh
cat >/dev/null; echo "{\"hookSpecificOutput\":{\"additionalContext\":\"note-$1\"}}"'
mk exit1.sh   '#!/bin/sh
cat >/dev/null; echo "boom" >&2; exit 1'
mk garbage.sh '#!/bin/sh
cat >/dev/null; echo "not json {"'
mk sleepy.sh  '#!/bin/sh
sleep 5'
mk echo.sh    '#!/bin/sh
cat > "$1"'

row() { printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4"; }
{
  echo "# comment"
  row PreToolUse    'bash'       all   "$FIX/exit2.sh"
  row PreToolUse    'read'       all   "$FIX/deny.sh"
  row PreToolUse    'write'      all   "$FIX/ctx.sh pre"
  row PostToolUse   'write'      all   "$FIX/ctx.sh post"
  row PreToolUse    'edit'       all   "$FIX/exit1.sh"
  row PreToolUse    'grep'       all   "$FIX/garbage.sh"
  row PreToolUse    'find'       all   "$FIX/missing-cmd.sh"
  row PreToolUse    'ls'         all   "$FIX/sleepy.sh"
  row PostToolUse   'edit'       child "$FIX/ctx.sh child"
  row PostToolUse   'bash'       all   "$FIX/echo.sh $FIX/payload-bash.json"
} > "$FIX/table.tsv"

cat > "$FIX/probe.ts" <<PROBE
import { readFileSync } from "node:fs";
import ext, { parseTable, parseActorsId, mapTool, buildPayload, interpret } from "$ROOT/extensions/cc-hooks.ts";
const out: Record<string, string> = {};
const handlers: Record<string, (e: any, c?: any) => any> = {};
ext({ on: (n, h) => { handlers[n] = h; } });
const ctx = { cwd: process.env.FIXDIR };
const call = (toolName: string, input: any, id = "c1") => handlers.tool_call({ toolName, input, toolCallId: id }, ctx);
const res = (toolName: string, input: any, id = "c1", isError = false) =>
  handlers.tool_result({ toolName, input, toolCallId: id, isError, content: [{ type: "text", text: "orig" }] }, ctx);

out.rows = String(parseTable(readFileSync(process.env.PI_HARNESS_CC_HOOKS_TABLE!, "utf8")).length);
out.argv1 = String(parseActorsId(["pi", "--actors-id", "abc"]));
out.argv2 = String(parseActorsId(["pi", "--actors-id=xyz"]));
out.argv3 = String(parseActorsId(["pi", "-p"]));
out.mBash = JSON.stringify(mapTool("bash", { command: "ls" }, "/work"));
out.mRead = JSON.stringify(mapTool("read", { path: "a/b.ts", offset: 3, limit: 4 }, "/work"));
out.mReadAbs = JSON.stringify(mapTool("read", { path: "/x/y" }, "/work"));
out.mWrite = JSON.stringify(mapTool("write", { path: "f", content: "C" }, "/work"));
out.mEdit = JSON.stringify(mapTool("edit", { path: "f", edits: [{ oldText: "a", newText: "b" }, { oldText: "c", newText: "d" }] }, "/work"));
out.pRoot = JSON.stringify(buildPayload("PreToolUse", "bash", { command: "x" }, "/work", "S"));
out.pChild = JSON.stringify(buildPayload("PreToolUse", "bash", { command: "x" }, "/work", "S", "k9"));
out.iExit2 = JSON.stringify(interpret("PreToolUse", 2, "", "why\n"));
out.iPostExit2 = JSON.stringify(interpret("PostToolUse", 2, "", "why"));

const b = await call("bash", { command: "git push" });
out.block2 = JSON.stringify(b);
const d = await call("read", { path: "f" });
out.blockDeny = JSON.stringify(d);
out.preCtxAllows = String((await call("write", { path: "f", content: "c" }, "w1")) === undefined);
const wr = await res("write", { path: "f", content: "c" }, "w1");
out.ctxTexts = JSON.stringify(wr?.content?.map((c: any) => c.text));
out.exit1 = String(await call("edit", { path: "f", edits: [] }));
out.garbage = String(await call("grep", {}));
out.missing = String(await call("find", {}));
const t0 = Date.now();
out.timeout = String(await call("ls", {}));
out.timeoutFast = String(Date.now() - t0 < 3000);
out.rootChildSkipped = String(await res("edit", { path: "f", edits: [] }, "e1"));
await res("bash", { command: "ls" }, "b1");
out.postErrIgnored = String(await res("write", {}, "e2", true) === undefined);
for (const [k, v] of Object.entries(out)) console.log(k + "=" + v);
PROBE

run() { env -u PI_SESSION_ID FIXDIR="$FIX" PI_HARNESS_CC_HOOKS_TABLE="$FIX/table.tsv" PI_HARNESS_CC_HOOKS_PRE_MS=700 "$@"; }
OUT="$(run node "$FIX/probe.ts" 2>&1)"; RC=$?
assert_status 0 "$RC" "the bridge module loads and the probe runs under node"
got() { printf '%s\n' "$OUT" | sed -n "s/^$1=//p"; }

assert_eq "$(got rows)" "10" "the table parser skips comments and reads every row"
assert_eq "$(got argv1)" "abc" "--actors-id X is read from argv"
assert_eq "$(got argv2)" "xyz" "--actors-id=X is read from argv"
assert_eq "$(got argv3)" "undefined" "a root session has no actors id"
assert_eq "$(got mBash)" '{"tool_name":"Bash","tool_input":{"command":"ls"}}' "bash maps to Bash {command}"
assert_eq "$(got mRead)" '{"tool_name":"Read","tool_input":{"file_path":"/work/a/b.ts","offset":3,"limit":4}}' "read maps to Read with absolute file_path, offset, limit"
assert_eq "$(got mReadAbs)" '{"tool_name":"Read","tool_input":{"file_path":"/x/y"}}' "an absolute read path is kept and absent offset/limit are omitted"
assert_eq "$(got mWrite)" '{"tool_name":"Write","tool_input":{"file_path":"/work/f","content":"C"}}' "write maps to Write {file_path, content}"
assert_eq "$(got mEdit)" '{"tool_name":"Edit","tool_input":{"file_path":"/work/f","old_string":"a","new_string":"b"}}' "edit maps to Edit from the first edit"
assert_eq "$(got pRoot)" '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"x"},"cwd":"/work","session_id":"S"}' "a root payload carries no agent fields"
assert_eq "$(got pChild)" '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"x"},"cwd":"/work","session_id":"S","agent_id":"pi-k9","agent_type":"pi-child"}' "a child payload carries agent_id and agent_type"
assert_eq "$(got iExit2)" '{"block":"why"}' "exit 2 blocks with stderr as the reason"
assert_eq "$(got iPostExit2)" '{}' "exit 2 never blocks a PostToolUse"
assert_eq "$(got block2)" '{"block":true,"reason":"owed: stop"}' "a PreToolUse hook exiting 2 blocks the call"
assert_eq "$(got blockDeny)" '{"block":true,"reason":"nope-deny"}' "permissionDecision deny blocks with its reason"
assert_eq "$(got preCtxAllows)" "true" "a PreToolUse additionalContext does not block"
assert_eq "$(got ctxTexts)" '["orig","note-pre","note-post"]' "pre and post additionalContext are appended to the result"
assert_eq "$(got exit1)" "undefined" "exit 1 fails open"
assert_eq "$(got garbage)" "undefined" "garbage stdout fails open"
assert_eq "$(got missing)" "undefined" "a missing command fails open"
assert_eq "$(got timeout)" "undefined" "a timeout fails open"
assert_eq "$(got timeoutFast)" "true" "a timed-out hook is killed, not waited for"
assert_eq "$(got rootChildSkipped)" "undefined" "a child-scope row is skipped in a root session"
assert_eq "$(got postErrIgnored)" "true" "an errored tool result gets no PostToolUse hooks"
assert_eq "$(sed -n 's/.*"hook_event_name":"\([A-Za-z]*\)".*"tool_name":"\([A-Za-z]*\)".*/\1 \2/p' "$FIX/payload-bash.json")" "PostToolUse Bash" "the hook really receives the payload on stdin"

# Child session: the child-scope row runs.
cat > "$FIX/child.ts" <<PROBE
import ext from "$ROOT/extensions/cc-hooks.ts";
const h: any = {}; ext({ on: (n: string, f: any) => { h[n] = f; } });
const r = await h.tool_result({ toolName: "edit", input: { path: "f", edits: [] }, toolCallId: "e1", content: [] }, { cwd: process.env.FIXDIR });
console.log(JSON.stringify(r?.content?.map((c: any) => c.text)));
PROBE
assert_eq "$(run node "$FIX/child.ts" --actors-id k1 2>&1)" '["note-child"]' "a child-scope row runs with --actors-id"

# Off switch and unreadable table.
cat > "$FIX/off.ts" <<PROBE
import ext from "$ROOT/extensions/cc-hooks.ts";
let n = 0; ext({ on: () => { n++; } }); console.log(n);
PROBE
assert_eq "$(PI_HARNESS_CC_HOOKS=off PI_HARNESS_CC_HOOKS_TABLE="$FIX/table.tsv" node "$FIX/off.ts" 2>&1)" "0" "PI_HARNESS_CC_HOOKS=off registers no handler"
assert_eq "$(PI_HARNESS_CC_HOOKS= PI_HARNESS_CC_HOOKS_TABLE="$FIX/table.tsv" node "$FIX/off.ts" 2>&1)" "6" "...and without it all six handlers are registered"
assert_eq "$(PI_HARNESS_CC_HOOKS_TABLE="$FIX/nope.tsv" node "$FIX/off.ts" 2>&1)" "0" "an unreadable table registers nothing"
# The shipped table: six rows, and neither jcodemunch session hook (see the table's own comment).
assert_eq "$(grep -vc '^#' "$ROOT/policy/cc-hooks.tsv")" "6" "the shipped table has six rows"
assert_eq "$(grep -v '^#' "$ROOT/policy/cc-hooks.tsv" | grep -cE '^(SessionStart|PreCompact)')" "0" "the shipped table carries no SessionStart or PreCompact row"

# ---- updatedInput rewrites and the lifecycle events ------------------------
mk rw1.sh  '#!/bin/sh
cat >/dev/null; echo "{\"hookSpecificOutput\":{\"updatedInput\":{\"command\":\"rewritten1\",\"file_path\":\"/new\"}}}"'
mk rw2.sh  '#!/bin/sh
cat >/dev/null; echo "{\"hookSpecificOutput\":{\"updatedInput\":{\"command\":\"rewritten2\"}}}"'
mk seen.sh '#!/bin/sh
cat > "$1"'
mk life.sh '#!/bin/sh
in=$(cat); src=$(printf "%s" "$in" | sed -n "s/.*\"source\":\"\([a-z]*\)\".*/\1/p")
printf "%s\n" "$in" >> "$1"
echo "{\"hookSpecificOutput\":{\"additionalContext\":\"ctx-$src\"}}"'
{
  row PreToolUse    'bash'  all   "$FIX/rw1.sh"
  row PreToolUse    'bash'  all   "$FIX/rw2.sh"
  row PreToolUse    'bash'  all   "$FIX/seen.sh $FIX/seen-bash.json"
  row PreToolUse    'read'  all   "$FIX/rw1.sh"
  row PreToolUse    'read'  all   "$FIX/exit2.sh"
  row SessionStart  '-'     all   "$FIX/life.sh $FIX/life.log"
  row PreCompact    '-'     all   "$FIX/life.sh $FIX/life.log"
  row SubagentStart '-'     child "$FIX/life.sh $FIX/life.log"
} > "$FIX/table2.tsv"

cat > "$FIX/life.ts" <<PROBE
import { readFileSync, existsSync } from "node:fs";
import ext from "$ROOT/extensions/cc-hooks.ts";
const h: any = {}; ext({ on: (n: string, f: any) => { h[n] = f; } });
const ctx = { cwd: process.env.FIXDIR };
const out: Record<string, string> = {};
const log = () => (existsSync(process.env.FIXDIR + "/life.log") ? readFileSync(process.env.FIXDIR + "/life.log", "utf8").trim().split("\n").filter(Boolean) : []);

const ev: any = { toolName: "bash", toolCallId: "r1", input: { command: "git status" } };
out.rwRet = String(await h.tool_call(ev, ctx));
out.rwInput = JSON.stringify(ev.input);
out.seenOrig = readFileSync(process.env.FIXDIR + "/seen-bash.json", "utf8").includes('"command":"git status"') ? "original" : "mutated";
const ev2: any = { toolName: "read", toolCallId: "r2", input: { path: "/old" } };
out.blockRet = JSON.stringify(await h.tool_call(ev2, ctx));
out.blockInput = JSON.stringify(ev2.input);

for (const reason of ["startup", "reload", "new", "resume", "fork"]) await h.session_start({ reason }, ctx);
out.srcs = log().map((l) => JSON.parse(l).source).join(",");
const first = await h.before_agent_start({}, ctx);
out.msg = JSON.stringify(first?.message?.customType) + String(first?.message?.content?.split("\n\n").length);
out.cleared = String(await h.before_agent_start({}, ctx));

const n0 = log().length;
out.preCompactRet = String(await h.session_before_compact({}, ctx));
out.preCompactNoCtx = String(await h.before_agent_start({}, ctx));
out.preCompactRan = String(log().length - n0);
await h.session_compact({}, ctx);
out.compactSrc = JSON.parse(log().at(-1)!).source;
out.compactCtx = JSON.stringify((await h.before_agent_start({}, ctx))?.message?.content);
out.subRoot = String(log().filter((l) => JSON.parse(l).hook_event_name === "SubagentStart").length);
out.noTranscript = String(log().every((l) => !l.includes("transcript_path")));
for (const [k, v] of Object.entries(out)) console.log(k + "=" + v);
PROBE
OUT="$(env -u PI_SESSION_ID FIXDIR="$FIX" PI_HARNESS_CC_HOOKS_TABLE="$FIX/table2.tsv" node "$FIX/life.ts" 2>&1)"
assert_eq "$(got rwRet)" "undefined" "a rewriting PreToolUse hook does not block"
assert_eq "$(got rwInput)" '{"command":"rewritten2"}' "two rewrites: the last one wins and is applied to event.input"
assert_eq "$(got seenOrig)" "original" "a later PreToolUse hook saw the original command"
assert_eq "$(got blockRet)" '{"block":true,"reason":"owed: stop"}' "a rewrite plus a block is blocked"
assert_eq "$(got blockInput)" '{"path":"/old"}' "...and the input is left unchanged"
assert_eq "$(got srcs)" "startup,startup,startup,resume,fork" "pi session_start reasons map to Claude Code SessionStart sources"
assert_eq "$(got msg)" '"cc-hooks"5' "queued SessionStart context is injected as one cc-hooks message"
assert_eq "$(got cleared)" "undefined" "...and delivered once, then cleared"
assert_eq "$(got preCompactRet)" "undefined" "session_before_compact returns nothing (never cancels)"
assert_eq "$(got preCompactRan)" "1" "PreCompact hooks still run"
assert_eq "$(got preCompactNoCtx)" "undefined" "PreCompact output is never injected"
assert_eq "$(got compactSrc)" "compact" "session_compact maps to SessionStart source=compact"
assert_eq "$(got compactCtx)" '"ctx-compact"' "...and its context reaches the next turn"
assert_eq "$(got subRoot)" "0" "SubagentStart does not run in a root session"
assert_eq "$(got noTranscript)" "true" "no payload carries transcript_path"

cat > "$FIX/sub.ts" <<PROBE
import { readFileSync } from "node:fs";
import ext from "$ROOT/extensions/cc-hooks.ts";
const h: any = {}; ext({ on: (n: string, f: any) => { h[n] = f; } });
const ctx = { cwd: process.env.FIXDIR };
const a = await h.before_agent_start({}, ctx); const b = await h.before_agent_start({}, ctx);
const lines = readFileSync(process.env.FIXDIR + "/life.log", "utf8").trim().split("\n").map((l) => JSON.parse(l));
console.log(JSON.stringify([a?.message?.content, String(b), lines.length, lines[0].hook_event_name, lines[0].agent_id, lines[0].agent_type]));
PROBE
rm -f "$FIX/life.log"
assert_eq "$(env -u PI_SESSION_ID FIXDIR="$FIX" PI_HARNESS_CC_HOOKS_TABLE="$FIX/table2.tsv" node "$FIX/sub.ts" --actors-id k7 2>&1)" \
  '["ctx-","undefined",1,"SubagentStart","pi-k7","pi-child"]' "SubagentStart runs once per child session, with agent_id/agent_type, and its context is delivered"

assert_summary
