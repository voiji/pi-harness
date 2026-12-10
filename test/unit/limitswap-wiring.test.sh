#!/usr/bin/env bash
# limitswap wiring: claude-for-pi records the account for the Pi process, and
# the cc-hooks rows pass that same process ID to limitswap's Pi hooks. Both
# halves name the Pi process as $PPID; this test makes sure that they agree.
# limitswap itself is a stub here; its own tests live in the limitswap repo.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"

FIX="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT
mkdir -p "$FIX/bin" "$FIX/home/.pi/agent" "$FIX/home/.claude-work" "$FIX/home/work"

# A stub limitswap that writes its arguments (one per line) to a file.
cat > "$FIX/bin/limitswap" <<'STUB'
#!/bin/sh
printf '%s\n' "$@" > "$LIMITSWAP_ARGS"
STUB
chmod +x "$FIX/bin/limitswap"

# 1. The shim passes its parent's process ID (the Pi process) to pick.
printf 'work\n' > "$FIX/home/.pi/agent/account"
chmod +x "$ROOT/test/fixtures/fake-claude"
# A small sh stands in for Pi: it writes its own $$, then starts the shim as a
# child (the trailing `:` keeps sh from exec-ing it). bash 3.2 has no $BASHPID.
(
  cd "$FIX/home/work" && HOME="$FIX/home" PI_HARNESS_TEST_AGENT_DIR="$FIX/home/.pi/agent" \
    PI_HARNESS_CLAUDE_BIN="$ROOT/test/fixtures/fake-claude" LIMITSWAP_ARGS="$FIX/shim.args" \
    PATH="$FIX/bin:$PATH" sh -c 'echo $$ > "$1"; bash "$2" > /dev/null 2>&1; :' _ "$FIX/shim.parent" "$ROOT/bin/claude-for-pi"
)
RECORDED="$(grep -A1 -x -- '--record-pid' "$FIX/shim.args" 2>/dev/null | tail -1)"
# Goes red when the shim does not call limitswap with --record-pid at all
# (without it, the next check could compare two empty values and pass).
assert_eq "$(printf '%s' "$RECORDED" | grep -cE '^[0-9]+$')" "1" "claude-for-pi calls limitswap pick with a numeric --record-pid"
assert_eq "$RECORDED" "$(cat "$FIX/shim.parent" 2>/dev/null)" "...and that number is the shim's parent process ID"

# 2. The table has the two limitswap rows, and each passes the bridge's own
#    process ID: run every limitswap row through the bridge's runHook.
cat > "$FIX/probe.ts" <<PROBE
import { readFileSync } from "node:fs";
import { loadTable, runHook } from "$ROOT/extensions/cc-hooks.ts";
const all = loadTable();
console.log("env=" + all.filter((r) => r.event === "env" && r.name === "LIMITSWAP_BIN").length);
const rows = all.filter((r) => r.command.includes("LIMITSWAP_BIN"));
console.log("rows=" + rows.map((r) => r.event + ":" + r.name).join(","));
const pids = [];
for (const r of rows) {
	await runHook(r.command, {}, 5000, process.cwd());
	const a = readFileSync(process.env.LIMITSWAP_ARGS, "utf8").split("\n");
	pids.push(a[a.indexOf("--harness") + 1] + ":" + a[a.indexOf("--pi-pid") + 1]);
}
console.log("args=" + pids.join(","));
console.log("pid=" + process.pid);
PROBE
OUT="$(env LIMITSWAP_BIN="$FIX/bin/limitswap" LIMITSWAP_ARGS="$FIX/hook.args" node "$FIX/probe.ts" 2>&1)"
got() { printf '%s\n' "$OUT" | sed -n "s/^$1=//p"; }
assert_eq "$(got env)" "1" "the table has the LIMITSWAP_BIN env row"
assert_eq "$(got rows)" "PreToolUse:spawn,PostToolUse:.*" "the table has the two limitswap hook rows"
PID="$(got pid)"
assert_eq "$(got args)" "pi:$PID,pi:$PID" "each row runs limitswap with --harness pi and the Pi process ID"

assert_summary
