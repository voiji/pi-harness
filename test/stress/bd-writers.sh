#!/usr/bin/env bash
set -uo pipefail
# Workspace spec section 5, Stage A (criterion S8): N concurrent bd writers for
# a fixed duration against a SCRATCH rig -- never the kit's own database.
#
#   bd-writers.sh run    <run-dir> [seconds] [writers] [embedded|server]
#   bd-writers.sh verify <run-dir>
#   bd-writers.sh status <run-dir>
#
# Each writer repeats one lane-shaped cycle: create, claim (+metadata),
# heartbeat, note, note-on-a-shared-issue, close. Every op goes through a
# bounded retry wrapper and is logged to that writer's own file (one writer
# per file). A sixth process polls `bd ready --json` as the hub does.
# `verify` compares every ACKNOWLEDGED write against `bd export` and prints
# counts with denominators. The exit code is not the verdict; result.md is.
RETRIES="${STAGEA_RETRIES:-5}"
PAUSE_MIN="${STAGEA_PAUSE_MIN:-2}"   # seconds between ops, uniform in [min,max]
PAUSE_MAX="${STAGEA_PAUSE_MAX:-8}"
POLL="${STAGEA_POLL:-5}"

now() { date +%s; }
iso() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# bdr <log> <faillog> <writer> <cycle> <op> <bd args...> -> stdout of the acked attempt
bdr() {
  local log="$1" fl="$2" w="$3" c="$4" op="$5"; shift 5
  local a=1 out rc err="$RUN/tmp/$w.err"
  while :; do
    out="$(bd -C "$RIG" --actor "$w" "$@" 2>"$err")"; rc=$?
    [ "$rc" -eq 0 ] && break
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(now)" "$w" "$c" "$op" "$a" "$rc" \
      "$(tr '\n\t' '  ' <"$err" | cut -c1-300)" >>"$fl"
    [ "$a" -ge "$RETRIES" ] && break
    sleep "$(awk -v a="$a" 'BEGIN{print 0.2*2^(a-1)}')"
    a=$((a+1))
  done
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(now)" "$w" "$c" "$op" "$a" "$rc" \
    "$(printf '%s' "$out" | head -1 | tr '\t' ' ')" >>"$log"
  printf '%s' "$out"
  return "$rc"
}

pause() { sleep "$(awk -v lo="$PAUSE_MIN" -v hi="$PAUSE_MAX" -v s="$RANDOM" 'BEGIN{srand(s); print lo+rand()*(hi-lo)}')"; }

writer() { # <name> <deadline> <shared-id>
  local w="$1" dl="$2" shared="$3" c=0 id
  local log="$RUN/$w.log" fl="$RUN/$w.fail"
  while [ "$(now)" -lt "$dl" ]; do
    c=$((c+1))
    id="$(bdr "$log" "$fl" "$w" "$c" create create "tok $w-c$c" --silent)" || { pause; continue; }
    pause
    bdr "$log" "$fl" "$w" "$c" claim update "$id" --status in_progress --assignee "$w" --set-metadata "round=$c" >/dev/null; pause
    bdr "$log" "$fl" "$w" "$c" heartbeat heartbeat "$id" >/dev/null; pause
    bdr "$log" "$fl" "$w" "$c" note note "$id" "NOTE $w-c$c" >/dev/null; pause
    bdr "$log" "$fl" "$w" "$c" shared note "$shared" "SHARED $w-c$c;" >/dev/null; pause
    bdr "$log" "$fl" "$w" "$c" close close "$id" --reason "GREEN $c of $c" >/dev/null; pause
  done
}

poller() { # <deadline>
  local dl="$1" c=0
  while [ "$(now)" -lt "$dl" ]; do
    c=$((c+1))
    bdr "$RUN/hub.log" "$RUN/hub.fail" hub "$c" ready ready --json >/dev/null
    sleep "$POLL"
  done
}

cmd_run() {
  RUN="${1:?run-dir}"; local secs="${2:-28800}" n="${3:-5}" mode="${4:-embedded}"
  [ -e "$RUN" ] && { echo "run: $RUN already exists; refusing to reuse a run directory" >&2; exit 2; }
  mkdir -p "$RUN/rig" "$RUN/tmp"; RUN="$(cd "$RUN" && pwd -P)"; RIG="$RUN/rig"
  local flag=""; [ "$mode" = server ] && flag="--server"
  ( cd "$RIG" && git init -q . && git config user.email s@s && git config user.name s \
      && bd init --prefix sa --non-interactive $flag >"$RUN/init.out" 2>&1 ) || { echo "run: bd init failed, see $RUN/init.out" >&2; exit 2; }
  local shared; shared="$(bd -C "$RIG" --actor hub create "shared note target" --silent)" || exit 2
  local start; start="$(now)"; local dl=$((start+secs))
  {
    printf 'start_epoch\t%s\nstart\t%s\nseconds\t%s\nwriters\t%s\nmode\t%s\nshared\t%s\n' "$start" "$(iso)" "$secs" "$n" "$mode" "$shared"
    printf 'retries\t%s\npause\t%s-%s\npoll\t%s\nbd\t%s\ndolt_mode\t%s\n' "$RETRIES" "$PAUSE_MIN" "$PAUSE_MAX" "$POLL" \
      "$(bd --version)" "$(python3 -I -c 'import json,sys;print(json.load(open(sys.argv[1]))["dolt_mode"])' "$RIG/.beads/metadata.json")"
  } >"$RUN/meta.tsv"
  local i; for i in $(seq 1 "$n"); do writer "w$i" "$dl" "$shared" & done
  poller "$dl" &
  wait
  printf 'end_epoch\t%s\nend\t%s\n' "$(now)" "$(iso)" >>"$RUN/meta.tsv"
  cmd_verify "$RUN"
}

cmd_status() {
  RUN="${1:?run-dir}"
  cat "$RUN/meta.tsv"
  printf 'acked-or-failed ops so far: %s\nfailed attempts so far: %s\n' \
    "$(cat "$RUN"/w*.log "$RUN"/hub.log 2>/dev/null | wc -l | tr -d ' ')" \
    "$(cat "$RUN"/*.fail 2>/dev/null | wc -l | tr -d ' ')"
  [ -f "$RUN/result.md" ] && echo "result: $RUN/result.md" || echo "result: not written yet (run still going, or it died)"
}

cmd_verify() {
  RUN="$(cd "${1:?run-dir}" && pwd -P)"; RIG="$RUN/rig"
  bd -C "$RIG" --actor hub export --all -o "$RUN/export.jsonl" >/dev/null 2>"$RUN/export.err" || {
    echo "verify: bd export failed, see $RUN/export.err" >&2; exit 3; }
  python3 -I - "$RUN" <<'PY'
import json, sys, glob, os, collections
run = sys.argv[1]
meta = dict(l.rstrip("\n").split("\t", 1) for l in open(f"{run}/meta.tsv"))
issues = [json.loads(l) for l in open(f"{run}/export.jsonl") if l.strip()]
issues = [d for d in issues if d.get("_type", "issue") == "issue"]
by_title = collections.defaultdict(list)
for d in issues: by_title[d.get("title", "")].append(d)
shared = next((d for d in issues if d["id"] == meta["shared"]), {})
shared_notes = shared.get("notes", "") or ""

ops = []  # ts, writer, cycle, op, attempts, rc, out
for f in sorted(glob.glob(f"{run}/w*.log")) + glob.glob(f"{run}/hub.log"):
    for l in open(f):
        p = l.rstrip("\n").split("\t")
        if len(p) >= 6: ops.append((int(p[0]), p[1], p[2], p[3], int(p[4]), int(p[5])))
fails = []
for f in glob.glob(f"{run}/*.fail"):
    for l in open(f):
        p = l.rstrip("\n").split("\t")
        if len(p) >= 7: fails.append(p)

acked = [o for o in ops if o[5] == 0]
unacked = [o for o in ops if o[5] != 0]
lost, dup = [], []
checked = collections.Counter()
for ts, w, c, op, a, rc in acked:
    if w == "hub": continue
    title = f"tok {w}-c{c}"
    rows = by_title.get(title, [])
    checked[op] += 1
    if op == "create":
        if len(rows) == 0: lost.append((op, title, "issue absent from export"))
        elif len(rows) > 1: dup.append((op, title, f"{len(rows)} issues"))
        continue
    if op == "shared":
        n = shared_notes.count(f"SHARED {w}-c{c};")
        if n == 0: lost.append((op, title, "token absent from shared issue notes"))
        elif n > 1: dup.append((op, title, f"{n} copies"))
        continue
    if not rows:
        lost.append((op, title, "issue absent")); continue
    d = rows[0]
    if op == "claim":
        # a later acked close keeps assignee and metadata, so both must survive
        if d.get("assignee") != w or str((d.get("metadata") or {}).get("round")) != str(c):
            lost.append((op, title, f"assignee={d.get('assignee')} metadata={d.get('metadata')}"))
    elif op == "note":
        n = (d.get("notes") or "").count(f"NOTE {w}-c{c}")
        if n == 0: lost.append((op, title, "note absent"))
        elif n > 1: dup.append((op, title, f"{n} copies"))
    elif op == "close":
        if d.get("status") != "closed" or d.get("close_reason") != f"GREEN {c} of {c}":
            lost.append((op, title, f"status={d.get('status')} reason={d.get('close_reason')}"))
    elif op == "heartbeat":
        pass  # a lease refresh leaves no durable field to compare; counted as acked only

expected_issues = sum(1 for o in acked if o[3] == "create" and o[1] != "hub") + 1
extra = len(issues) - expected_issues
lock_shaped = [f for f in fails if "lock" in f[6].lower()]
ts_all = sorted(o[0] for o in ops)
gap = max((b - a for a, b in zip(ts_all, ts_all[1:])), default=0)
start = int(meta["start_epoch"]); end = int(meta.get("end_epoch", ts_all[-1] if ts_all else start))
per_writer = collections.Counter(o[1] for o in acked)
write_acked = sum(1 for o in acked if o[1] != "hub")
verified = write_acked - checked["heartbeat"]

ok = (not lost and not dup and not unacked and extra == 0
      and end - start >= int(meta["seconds"]) and gap <= 120)
L = []
L.append(f"# Stage A (S8) result: {'PASS' if ok else 'FAIL'}\n")
L.append(f"Run: `{run}`. Mode: {meta.get('dolt_mode')} ({meta.get('mode')}). {meta.get('bd')}.")
L.append(f"Start {meta.get('start')}, end {meta.get('end','(not recorded)')}; wall {end-start} s of {meta['seconds']} s requested.")
L.append(f"Writers: {meta['writers']} plus one `bd ready` poller every {meta['poll']} s. Pause between ops: {meta['pause']} s. Retry cap: {meta['retries']}.\n")
L.append("| Measure | Count |")
L.append("|---|---|")
L.append(f"| Lost writes | {len(lost)} of {verified} acknowledged writes checked against the export |")
L.append(f"| Duplicated writes | {len(dup)} of {verified} |")
L.append(f"| Issues in export vs acknowledged creates (+1 shared) | {len(issues)} of {expected_issues} (difference {extra}) |")
L.append(f"| Ops that failed after all retries | {len(unacked)} of {len(ops)} ops |")
L.append(f"| Failed attempts before a retry | {len(fails)} of {len(ops)+len(fails)-len(unacked)} attempts |")
L.append(f"| ... of which lock-shaped (stderr contains \"lock\") | {len(lock_shaped)} of {len(fails)} |")
L.append(f"| Heartbeats acknowledged, not verifiable from the export | {checked['heartbeat']} |")
L.append(f"| Poller reads acknowledged | {per_writer.get('hub',0)} |")
L.append(f"| Longest silence between any two ops | {gap} s (over 120 s means the machine slept or bd hung) |")
L.append("")
L.append("Acknowledged ops per writer: " + ", ".join(f"{k} {v}" for k, v in sorted(per_writer.items())))
L.append("Checked by op: " + ", ".join(f"{k} {v}" for k, v in sorted(checked.items())))
for name, rows in (("Lost", lost), ("Duplicated", dup)):
    if rows:
        L.append(f"\n## {name} (first 20)\n")
        L += [f"- {op} `{t}`: {why}" for op, t, why in rows[:20]]
if unacked:
    L.append("\n## Failed after all retries (first 20)\n")
    L += [f"- {o[1]} cycle {o[2]} {o[3]} rc={o[5]}" for o in unacked[:20]]
if fails:
    L.append("\n## Failed attempts, distinct stderr (top 10)\n")
    for msg, n in collections.Counter(f[6][:160] for f in fails).most_common(10):
        L.append(f"- {n}x `{msg}`")
open(f"{run}/result.md", "w").write("\n".join(L) + "\n")
print("\n".join(L))
sys.exit(0 if ok else 1)
PY
}

case "${1-}" in
  run)    shift; cmd_run "$@" ;;
  verify) shift; cmd_verify "$@" ;;
  status) shift; cmd_status "$@" ;;
  *) echo "usage: bd-writers.sh run <run-dir> [seconds] [writers] [embedded|server] | verify <run-dir> | status <run-dir>" >&2; exit 2 ;;
esac
