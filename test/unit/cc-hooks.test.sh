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
assert_eq "$(PI_HARNESS_CC_HOOKS= PI_HARNESS_CC_HOOKS_TABLE="$FIX/table.tsv" node "$FIX/off.ts" 2>&1)" "8" "...and without it all eight handlers are registered"
assert_eq "$(PI_HARNESS_CC_HOOKS_TABLE="$FIX/nope.tsv" node "$FIX/off.ts" 2>&1)" "0" "an unreadable table registers nothing"
# The shipped table, and neither jcodemunch session hook (see the table's own comment).
assert_eq "$(grep -vc '^#' "$ROOT/policy/cc-hooks.tsv")" "13" "the shipped table has thirteen rows (six hooks, the guard's env row, the question block, two safety-net rows, three limitswap rows)"
assert_eq "$(grep -v '^#' "$ROOT/policy/cc-hooks.tsv" | grep -c 'docledger')" "0" "no row runs docledger, which has had no hook entry point since its strip"
assert_eq "$(grep -v '^#' "$ROOT/policy/cc-hooks.tsv" | grep -c 'OWED_VERIFY_HOOK' )" "2" "the verification guard is shipped once, through its env row..."
assert_eq "$(grep -v '^#' "$ROOT/policy/cc-hooks.tsv" | grep 'OWED_VERIFY_HOOK' | grep -v '^env' | cut -f3)" "all,closed" "...and fails closed"
assert_eq "$(grep -v '^#' "$ROOT/policy/cc-hooks.tsv" | grep -c '\.claude/hooks/block-owed')" "1" "...from the repository's own copy only"
assert_eq "$(grep -v '^#' "$ROOT/policy/cc-hooks.tsv" | grep -c 'HOME/\.claude/hooks/block-owed')" "0" "...never from a global copy under ~/.claude/hooks"

# ---- the owed-verification guard comes from the repository's own copy ----
# Goes red when: the env row stops resolving from the session's repository, the
# row runs the guard twice, or a repository without the file blocks bash.
# The two shipped rows, verbatim, against a stub guard that logs every run.
grep -v '^#' "$ROOT/policy/cc-hooks.tsv" | grep 'OWED_VERIFY_HOOK' > "$FIX/owed.tsv"
for r in withhook nohook; do
  git init -q "$FIX/$r"
done
mkdir -p "$FIX/withhook/.claude/hooks"
cat > "$FIX/withhook/.claude/hooks/block-owed-verification.sh" <<OWED
#!/bin/sh
in=\$(cat); echo ran >> "$FIX/owed.log"
case "\$in" in *'git push'*) [ -f "$FIX/withhook/marker" ] && { echo "owed: verify first" >&2; exit 2; } ;; esac
exit 0
OWED
chmod +x "$FIX/withhook/.claude/hooks/block-owed-verification.sh"
touch "$FIX/withhook/marker"
cat > "$FIX/owed.ts" <<PROBE
import ext from "$ROOT/extensions/cc-hooks.ts";
const h: any = {}; ext({ on: (n: string, f: any) => { h[n] = f; } });
const ctx = { cwd: process.cwd() };
const r1 = h.tool_call ? await h.tool_call({ toolName: "bash", input: { command: "git push origin main" }, toolCallId: "p1" }, ctx) : undefined;
const r2 = h.tool_call ? await h.tool_call({ toolName: "bash", input: { command: "ls" }, toolCallId: "p2" }, ctx) : undefined;
console.log("push=" + String(r1?.block ?? false));
console.log("ls=" + String(r2?.block ?? false));
PROBE
owed() { ( cd "$FIX/$1" && env -u PI_SESSION_ID -u OWED_VERIFY_HOOK PI_HARNESS_CC_HOOKS_TABLE="$FIX/owed.tsv" node "$FIX/owed.ts" 2>&1 ); }
rm -f "$FIX/owed.log"
OUT="$(owed withhook)"
assert_eq "$(got push)" "true" "in a repository with the guard, a push with an active marker is blocked"
assert_eq "$(got ls)" "false" "...and another bash call runs"
assert_eq "$(grep -c ran "$FIX/owed.log")" "2" "...and the guard ran exactly once per call (push once, ls once)"
rm -f "$FIX/owed.log"
OUT="$(owed nohook)"
assert_eq "$(got push)" "false" "in a repository without the guard, bash calls run (the closed row is dropped, not blocking)"
assert_eq "$([ -f "$FIX/owed.log" ] && echo ran || echo none)" "none" "...and no guard ran at all"
assert_eq "$(grep -v '^#' "$ROOT/policy/cc-hooks.tsv" | grep -cE $'^PreToolUse\tquestion\tchild\t')" "1" "children get a PreToolUse row that refuses the question tool"
assert_eq "$(grep -v '^#' "$ROOT/policy/cc-hooks.tsv" | grep 'CC_SAFETY_NET_BIN' | grep -v '^env' | cut -f2,3)" $'bash\tall' "the safety net guards bash only and fails open"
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

# ---- env rows and the Stop event --------------------------------------------
mkdir -p "$FIX/plug/src"
mk stopblock.sh '#!/bin/sh
in=$(cat); printf "%s\n" "$in" >> "$1"
echo "{\"decision\":\"block\",\"reason\":\"fix these claims\"}"'
mk stopmsg.sh '#!/bin/sh
cat >/dev/null; echo "{\"systemMessage\":\"just advice\"}"'
{
  row env   'FIXPLUG'  all "$FIX/plug"
  row env   'FIXNONE'  all "$FIX/nowhere"
  row Stop  '-' all "$FIX/stopblock.sh $FIX/stop.log"
  row PostToolUse 'read' all 'echo ${FIXPLUG}/x'
  row PostToolUse 'read' all 'echo ${FIXNONE}/x'
  row PostToolUse 'read' all 'echo $FIXNONE'
  row PostToolUse 'read' all 'echo $FIXNONEXTRA'
} > "$FIX/table3.tsv"
cat > "$FIX/stop.ts" <<PROBE
import { readFileSync } from "node:fs";
import ext, { interpret, parseTable, applyEnv, dropUnresolved } from "$ROOT/extensions/cc-hooks.ts";
const out: Record<string, string> = {};
out.iBlock = JSON.stringify(interpret("Stop", 0, '{"decision":"block","reason":"R"}', ""));
out.iMsg = JSON.stringify(interpret("Stop", 0, '{"systemMessage":"M"}', ""));
out.iExit2 = JSON.stringify(interpret("Stop", 2, "", "why"));
out.iGarbage = JSON.stringify(interpret("Stop", 0, "nope", ""));
out.iPostDecision = JSON.stringify(interpret("PostToolUse", 0, '{"decision":"block","reason":"R"}', ""));
const rows = parseTable(readFileSync(process.env.PI_HARNESS_CC_HOOKS_TABLE!, "utf8"));
const env: any = {};
const unset = applyEnv(rows, env);
out.envSet = String(env.FIXPLUG === process.env.FIXDIR + "/plug");
out.envUnset = JSON.stringify([...unset]);
out.dropped = JSON.stringify(dropUnresolved(rows, unset).filter((r) => r.event === "PostToolUse").map((r) => r.command));
const pre: any = { FIXPLUG: "/keep" }; applyEnv(rows, pre);
out.envKeeps = pre.FIXPLUG;

const h: any = {}; ext({ on: (n: string, f: any) => { h[n] = f; } });
out.processEnv = String(process.env.FIXPLUG === process.env.FIXDIR + "/plug");
const notes: string[] = [];
const ctx = { cwd: process.env.FIXDIR, ui: { notify: (m: string) => notes.push(m) } };
const first = await h.agent_before_settle({ entries: [{ type: "x" }] }, ctx);
out.stopBlock = JSON.stringify([first?.continue, first?.entries?.length, first?.entries?.[1]?.type, first?.entries?.[1]?.customType, first?.entries?.[1]?.content]);
const second = await h.agent_before_settle({ entries: [] }, ctx);
out.stopNoLoop = String(second);
const third = await h.agent_before_settle({ entries: [] }, ctx);
out.stopAgain = String(third?.continue);
const lines = readFileSync(process.env.FIXDIR + "/stop.log", "utf8").trim().split("\n").map((l) => JSON.parse(l));
out.active = lines.map((l) => l.stop_hook_active).join(",");
out.stopPayload = JSON.stringify([lines[0].hook_event_name, lines[0].cwd === process.env.FIXDIR, "transcript_path" in lines[0]]);
for (const [k, v] of Object.entries(out)) console.log(k + "=" + v);
PROBE
rm -f "$FIX/stop.log"
# STOP_MAX=1 pins the one-continuation behaviour these assertions describe; the counted cap is tested below.
OUT="$(env -u PI_SESSION_ID -u FIXPLUG FIXDIR="$FIX" PI_HARNESS_CC_HOOKS_TABLE="$FIX/table3.tsv" PI_HARNESS_CC_HOOKS_STOP_MAX=1 node "$FIX/stop.ts" 2>&1)"
assert_eq "$(got iBlock)" '{"block":"R"}' "Stop decision:block is a block with its reason"
assert_eq "$(got iMsg)" '{"message":"M"}' "Stop systemMessage is a user message, not a block"
assert_eq "$(got iExit2)" '{"block":"why"}' "Stop exit 2 blocks with stderr"
assert_eq "$(got iGarbage)" '{}' "Stop garbage output fails open"
assert_eq "$(got iPostDecision)" '{}' "a top-level decision is only honoured on Stop"
assert_eq "$(got envSet)" "true" "an env row exports NAME when its path exists"
assert_eq "$(got envUnset)" '["FIXNONE"]' "...and leaves it unset when the path does not exist"
assert_eq "$(got envKeeps)" "/keep" "an already-set variable is never overridden"
assert_eq "$(got dropped)" '["echo ${FIXPLUG}/x","echo $FIXNONEXTRA"]' "rows using an unset env-row variable are dropped (braced and bare), others kept"
assert_eq "$(got processEnv)" "true" "the bridge exports env rows into process.env at load"
assert_eq "$(got stopBlock)" '[true,2,"custom_message","cc-hooks","fix these claims"]' "a Stop block appends a message entry and requests one continuation"
assert_eq "$(got stopNoLoop)" "undefined" "the settle after the continuation is never re-blocked"
assert_eq "$(got stopAgain)" "true" "...and the guard re-arms for the next independent run"
assert_eq "$(got active)" "false,true,false" "stop_hook_active is true exactly on the settle after a continuation"
assert_eq "$(got stopPayload)" '["Stop",true,false]' "the Stop payload carries cwd and no transcript_path"

cat > "$FIX/stopmsg.ts" <<PROBE
import ext from "$ROOT/extensions/cc-hooks.ts";
const h: any = {}; ext({ on: (n: string, f: any) => { h[n] = f; } });
const notes: string[] = [];
const r = await h.agent_before_settle({ entries: [] }, { cwd: process.env.FIXDIR, ui: { notify: (m: string) => notes.push(m) } });
const r2 = await h.agent_before_settle({ entries: [] }, { cwd: process.env.FIXDIR });
console.log(JSON.stringify([String(r), notes, String(r2)]));
PROBE
printf 'Stop\t-\tall\t%s\n' "$FIX/stopmsg.sh" > "$FIX/table4.tsv"
assert_eq "$(env FIXDIR="$FIX" PI_HARNESS_CC_HOOKS_TABLE="$FIX/table4.tsv" node "$FIX/stopmsg.ts" 2>&1)" '["undefined",["just advice"],"undefined"]' \
  "a Stop systemMessage is shown to the user and neither continues the run nor errors without a UI"

# ---- fail-closed rows, ask, UserPromptSubmit, the counted Stop cap -----------
mk ok-silent.sh '#!/bin/sh
cat >/dev/null; exit 0'
mk ask.sh '#!/bin/sh
cat >/dev/null; echo "{\"hookSpecificOutput\":{\"permissionDecision\":\"ask\",\"permissionDecisionReason\":\"looks risky\"}}"'
mk ups-block.sh '#!/bin/sh
cat >/dev/null; echo "no secrets in prompts" >&2; exit 2'
mk ups-json.sh '#!/bin/sh
cat >/dev/null; echo "{\"decision\":\"block\",\"reason\":\"json-no\"}"'
mk ups-ctx.sh '#!/bin/sh
in=$(cat); printf "%s\n" "$in" > "$1"; echo "plain context line"'
{
  row PreToolUse  'edit'  all,closed  "$FIX/exit1.sh"
  row PreToolUse  'find'  all,closed  "$FIX/missing-cmd.sh"
  row PreToolUse  'ls'    all,closed  "$FIX/sleepy.sh"
  row PreToolUse  'grep'  all,closed  "$FIX/garbage.sh"
  row PreToolUse  'read'  all,closed  "$FIX/ok-silent.sh"
  row PreToolUse  'write' all         "$FIX/ask.sh"
  row PreToolUse  'bash'  all,bogus   "$FIX/exit2.sh"
  row PreToolUse  'bash'  child,closed "$FIX/exit1.sh"
} > "$FIX/table5.tsv"
cat > "$FIX/closed.ts" <<PROBE
import { readFileSync } from "node:fs";
import ext, { parseTable, interpret } from "$ROOT/extensions/cc-hooks.ts";
const out: Record<string, string> = {};
const rows = parseTable(readFileSync(process.env.PI_HARNESS_CC_HOOKS_TABLE!, "utf8"));
out.parsed = JSON.stringify(rows.map((r) => [r.name, r.scope, r.closed]));
out.iAsk = JSON.stringify(interpret("PreToolUse", 0, '{"hookSpecificOutput":{"permissionDecision":"ask"}}', ""));
const h: any = {}; ext({ on: (n: string, f: any) => { h[n] = f; } });
const ctx = { cwd: process.env.FIXDIR };
const call = async (toolName: string) => JSON.stringify((await h.tool_call({ toolName, input: {}, toolCallId: "x" }, ctx)) ?? null);
out.exit1 = await call("edit");
out.missing = await call("find");
out.timeout = await call("ls");
out.garbage = await call("grep");
out.silent = await call("read");
out.ask = await call("write");
out.rootSkipsChildClosed = await call("bash");
for (const [k, v] of Object.entries(out)) console.log(k + "=" + v);
PROBE
OUT="$(env -u PI_SESSION_ID FIXDIR="$FIX" PI_HARNESS_CC_HOOKS_TABLE="$FIX/table5.tsv" PI_HARNESS_CC_HOOKS_PRE_MS=700 node "$FIX/closed.ts" 2>&1)"
assert_eq "$(got parsed)" '[["edit","all",true],["find","all",true],["ls","all",true],["grep","all",true],["read","all",true],["write","all",false],["bash","child",true]]' \
  "the scope field takes a closed flag; a row with an unknown flag is dropped"
assert_eq "$(got iAsk)" '{"block":"needs approval: asked by hook"}' "permissionDecision ask blocks: pi has no approval prompt to hand it to"
assert_eq "$(got ask)" '{"block":true,"reason":"needs approval: looks risky"}' "...and the ask reason reaches the model"
assert_eq "$(got exit1 | grep -c 'fails closed')" "1" "a closed row that exits 1 blocks the call"
assert_eq "$(got missing | grep -c 'fails closed')" "1" "a closed row whose command is missing blocks the call"
assert_eq "$(got timeout | grep -c 'did not finish')" "1" "a closed row that times out blocks the call"
assert_eq "$(got garbage)" "null" "a closed row that exits 0 with garbage stdout still passes"
assert_eq "$(got silent)" "null" "a closed row that exits 0 silently passes"
assert_eq "$(got rootSkipsChildClosed)" "null" "a closed child-scope row is still skipped in a root session"

{
  row UserPromptSubmit '-' all "$FIX/ups-ctx.sh $FIX/ups.json"
} > "$FIX/table6.tsv"
{
  row UserPromptSubmit '-' all "$FIX/ups-block.sh"
} > "$FIX/table7.tsv"
{
  row UserPromptSubmit '-' all "$FIX/ups-json.sh"
} > "$FIX/table8.tsv"
cat > "$FIX/ups.ts" <<PROBE
import ext, { interpret } from "$ROOT/extensions/cc-hooks.ts";
const out: Record<string, string> = {};
out.iPlain = JSON.stringify(interpret("UserPromptSubmit", 0, "hello\n", ""));
out.iExit2 = JSON.stringify(interpret("UserPromptSubmit", 2, "", "nope"));
out.iJsonCtx = JSON.stringify(interpret("UserPromptSubmit", 0, '{"hookSpecificOutput":{"additionalContext":"C"}}', ""));
const h: any = {}; ext({ on: (n: string, f: any) => { h[n] = f; } });
const notes: string[] = [];
const ctx = { cwd: process.env.FIXDIR, ui: { notify: (m: string) => notes.push(m) } };
const typed = await h.input({ text: "fix the bug", source: "interactive" }, ctx);
out.typed = JSON.stringify(typed ?? null);
const ext1 = await h.input({ text: "from an extension", source: "extension" }, ctx);
out.extension = JSON.stringify(ext1 ?? null);
const bas = await h.before_agent_start({}, ctx);
out.injected = JSON.stringify(bas?.message ?? null);
out.notes = JSON.stringify(notes);
for (const [k, v] of Object.entries(out)) console.log(k + "=" + v);
PROBE
cat > "$FIX/upsblock.ts" <<PROBE
import ext from "$ROOT/extensions/cc-hooks.ts";
const h: any = {}; ext({ on: (n: string, f: any) => { h[n] = f; } });
const notes: string[] = [];
const ctx = { cwd: process.env.FIXDIR, ui: { notify: (m: string) => notes.push(m) } };
const typed = await h.input({ text: "x", source: "interactive" }, ctx);
const rpc = await h.input({ text: "x", source: "rpc" }, ctx);
console.log(JSON.stringify([typed ?? null, rpc ?? null, notes]));
PROBE
rm -f "$FIX/ups.json"
OUT="$(env -u PI_SESSION_ID FIXDIR="$FIX" PI_HARNESS_CC_HOOKS_TABLE="$FIX/table6.tsv" node "$FIX/ups.ts" 2>&1)"
assert_eq "$(got iPlain)" '{"context":"hello"}' "UserPromptSubmit plain stdout is context, as in Claude Code"
assert_eq "$(got iExit2)" '{"block":"nope"}' "UserPromptSubmit exit 2 blocks with stderr"
assert_eq "$(got iJsonCtx)" '{"context":"C"}' "UserPromptSubmit additionalContext is context"
assert_eq "$(got typed)" '{"action":"continue"}' "a typed prompt with only context passes"
assert_eq "$(got injected)" '{"customType":"cc-hooks","content":"plain context line","display":false}' "...and its context arrives with the next before_agent_start"
assert_eq "$(got extension)" '{"action":"continue"}' "a prompt sent by an extension runs no UserPromptSubmit hook"
assert_eq "$(sed -n 's/.*"hook_event_name":"\([A-Za-z]*\)".*"prompt":"\([^"]*\)".*/\1 \2/p' "$FIX/ups.json")" "UserPromptSubmit fix the bug" "the hook receives the prompt text on stdin"
assert_eq "$(env -u PI_SESSION_ID FIXDIR="$FIX" PI_HARNESS_CC_HOOKS_TABLE="$FIX/table7.tsv" node "$FIX/upsblock.ts" 2>&1)" \
  '[{"action":"handled"},{"action":"continue"},["no secrets in prompts"]]' \
  "a UserPromptSubmit block drops a typed prompt and tells the user, but never drops an rpc task (a child's)"
assert_eq "$(env -u PI_SESSION_ID FIXDIR="$FIX" PI_HARNESS_CC_HOOKS_TABLE="$FIX/table8.tsv" node "$FIX/upsblock.ts" 2>&1)" \
  '[{"action":"handled"},{"action":"continue"},["json-no"]]' "a UserPromptSubmit decision:block blocks too"

cat > "$FIX/stopcap.ts" <<PROBE
import { readFileSync } from "node:fs";
import ext from "$ROOT/extensions/cc-hooks.ts";
const h: any = {}; ext({ on: (n: string, f: any) => { h[n] = f; } });
const notes: string[] = [];
const ctx = { cwd: process.env.FIXDIR, ui: { notify: (m: string) => notes.push(m) } };
const r: string[] = [];
for (let i = 0; i < 4; i++) r.push(String((await h.agent_before_settle({ entries: [] }, ctx))?.continue));
await h.before_agent_start({}, ctx);
r.push(String((await h.agent_before_settle({ entries: [] }, ctx))?.continue));
const active = readFileSync(process.env.FIXDIR + "/stop.log", "utf8").trim().split("\n").map((l) => JSON.parse(l).stop_hook_active).join(",");
console.log(JSON.stringify([r.join(","), active, notes.filter((n) => n.includes("cap")).length]));
PROBE
rm -f "$FIX/stop.log"; printf 'Stop\t-\tall\t%s\n' "$FIX/stopblock.sh $FIX/stop.log" > "$FIX/table9.tsv"
assert_eq "$(env -u PI_SESSION_ID FIXDIR="$FIX" PI_HARNESS_CC_HOOKS_TABLE="$FIX/table9.tsv" PI_HARNESS_CC_HOOKS_STOP_MAX=3 node "$FIX/stopcap.ts" 2>&1)" \
  '["true,true,true,undefined,true","false,true,true,true,false",1]' \
  "a hook that always blocks gets STOP_MAX continuations, then the user is told the cap ended the turn; a new prompt resets the count"
rm -f "$FIX/stop.log"
assert_eq "$(env -u PI_SESSION_ID -u PI_HARNESS_CC_HOOKS_STOP_MAX FIXDIR="$FIX" PI_HARNESS_CC_HOOKS_TABLE="$FIX/table9.tsv" node "$FIX/stopcap.ts" 2>&1 | cut -d'"' -f2)" \
  "true,true,true,undefined,true" "the default cap is three continuations"

assert_summary
