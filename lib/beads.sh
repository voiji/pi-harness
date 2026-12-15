#!/usr/bin/env bash
# Every bd call in this kit goes through this file, for two reasons that are
# both measured rather than stylistic.
#
# 1. ADDRESSING. All harness state lives in THIS kit's .beads -- including
#    the state of lanes that build other repositories. bd WILL resolve a
#    database by walking up from the cwd (spec fact 1), and a builder's cwd
#    is a sibling lane worktree, so letting it auto-discover would write
#    harness state into whatever project database sits above the lane.
#    `bd -C <kit root>` aims every call instead (fact 15: -C works from an
#    unrelated cwd).
# 2. ACTOR. Ownership is by ASSIGNEE (facts 14, 23). pi-actors' `spawn` has
#    no `env` argument, so --actor cannot arrive as an environment variable
#    and must be explicit on every call -- otherwise every builder is the
#    same actor and the ownership check collapses into mutual sabotage.
#
# Returns (every beads_* query below, mirroring lib/status.sh's convention):
#   0 success (including a legitimately empty result)
#   2 bd answered but its output could not be parsed (treated as an error,
#     never as silence -- a parse failure that printed nothing used to read
#     as "there is nothing", which is the exact bug bin/board shipped with
#     when it lost status_dir and still printed a confident empty summary)
#   3 bd itself exited nonzero (unreachable database, no beads project,
#     etc.) -- a diagnostic naming the function and bd's exit code goes to
#     stderr, and NOTHING is printed on stdout, so a caller can never read
#     "bd didn't answer" as "bd said there is nothing".
BEADS_VERDICTS='GREEN RED PARKED-LIMIT LOST'
BEADS_COUNTS_RE='^[0-9]+ of [0-9]+$'
BEADS_CONDITION_PREFIX='CONDITION:'
# Five rounds with escalation at four, mirroring the SDD process that built
# this kit. The owner's brief said "no endless loops".
BEADS_ROUND_CAP=5

# The checkout that holds the database. A linked git worktree of the kit has
# no database of its own (.beads/embeddeddolt is not in git), and
# `bd -C <worktree>` does not follow the worktree link: measured with bd 1.3.4,
# a worktree under $HOME resolved to ~/.beads instead of the kit (ph-12xe).
# So a linked worktree maps to its main checkout. Anything else maps to itself.
beads_main_checkout() { # <dir>
  local common
  common="$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common=""
  case "$common" in
    */.git) printf '%s\n' "${common%/.git}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}
BEADS_KIT_ROOT="$(beads_main_checkout "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)")"

# Overridable so suites run against a mktemp rig. Deliberately NOT
# $PWD-derived: see reason 1 above.
beads_dir() { printf '%s\n' "${PI_HARNESS_BEADS_DIR:-$BEADS_KIT_ROOT}"; }

beads_as() { # <actor> <bd args...>
  local actor="${1-}"
  [ -n "$actor" ] || { printf 'beads_as: refusing a bd call with no actor\n' >&2; return 2; }
  shift
  bd -C "$(beads_dir)" --actor "$actor" "$@"
}

beads_hub() { beads_as "${PI_HARNESS_HUB_ACTOR:-hub}" "$@"; }

beads_valid_verdict() { # <text>
  local w; for w in $BEADS_VERDICTS; do [ "${1-}" = "$w" ] && return 0; done; return 1
}
beads_valid_counts() { [[ "${1-}" =~ $BEADS_COUNTS_RE ]]; }

# `bd show --json` returns a LIST on this version; every parser below
# normalises with `d[0] if isinstance(d,list) else d` rather than assuming.
beads_issue_status() { # <issue> -> status | 0 ok | 2 parse failure | 3 bd failure
  local id="${1-}" out rc
  out="$(beads_hub show "$id" --json 2>/dev/null)"; rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'beads_issue_status: bd show %s failed (exit %s)\n' "$id" "$rc" >&2
    return 3
  fi
  printf '%s' "$out" | python3 -c '
import json,sys
try:
    d=json.load(sys.stdin)
    r=d[0] if isinstance(d,list) else d
    print(r.get("status",""))
except Exception:
    sys.exit(2)
'
  rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'beads_issue_status: could not parse bd show %s output (exit %s)\n' "$id" "$rc" >&2
    return "$rc"
  fi
}

beads_issue_assignee() { # <issue> -> assignee (empty when none) | 0 ok | 2 parse failure | 3 bd failure
  local out
  out="$(beads_hub show "${1-}" --json 2>/dev/null)" || return 3
  printf '%s' "$out" | python3 -c '
import json,sys
try:
    d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d
    print(r.get("assignee") or "")
except Exception:
    sys.exit(2)
'
}

# Particular care here: 0 is a MEANINGFUL value (an unstamped step), and
# bin/verdict compares it against BEADS_ROUND_CAP. A version that printed 0
# on failure (the brief's own draft did) would read a database failure as
# "round 0" and the lane would never park -- the exact silent-healthy shape
# ruling 10 fixed in beads_stale. On failure this prints NOTHING and
# returns nonzero; only a successfully parsed round, stamped or not, ever
# prints a number.
beads_round() { # <issue> -> round number | 0 ok | 2 parse failure | 3 bd failure
  local id="${1-}" out rc
  out="$(beads_hub show "$id" --json 2>/dev/null)"; rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'beads_round: bd show %s failed (exit %s)\n' "$id" "$rc" >&2
    return 3
  fi
  printf '%s' "$out" | python3 -c '
import json,sys
try:
    d=json.load(sys.stdin)
    r=d[0] if isinstance(d,list) else d
    m=r.get("metadata") or {}
    print(int(m.get("round",0)))
except Exception:
    sys.exit(2)
'
  rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'beads_round: could not parse bd show %s output (exit %s)\n' "$id" "$rc" >&2
    return "$rc"
  fi
}

# Measured (ruling 11): `bd ready --json` rows carry NO `assignee` field at
# all, so that check is inert -- kept only in case bd starts populating it.
# Measured further (Task 2 Step 6, the mutation that stripped both
# `continue`s below): `bd ready` already excludes a claimed step from its
# OWN output before this python ever sees it (fact 20), so NEITHER line is
# load-bearing here -- the mutation reddened nothing. That is unlike
# beads_gate_ready below, where fact 12 measured bd does NOT do the
# equivalent exclusion and the filter is load-bearing (covered in Task 10,
# not here). Both lines stay as defensive belt-and-suspenders against this
# command's own json shape, not as the dedupe mechanism. The actual monitor
# for a regression in bd's own exclusion behaviour is
# test/unit/beads.test.sh's "bd ready itself excludes the claimed step from
# its own output" assertion, which reads bd's raw JSON directly, bypassing
# this filter entirely -- a filter you keep and a regression you watch for
# through that same filter's output are mutually exclusive, because the
# filter would quietly absorb the exact regression the monitor exists to
# catch.
# Ruling 19. `bd update --set-metadata` carries NO ownership check at all
# (see the comment above bin/dispatch's round derivation): any actor,
# including the capped assignee itself, can lower its own stored round and
# dodge BEADS_ROUND_CAP forever. The stored round alone is therefore not
# trustworthy as a cap input. But every RED verdict (bin/verdict) leaves
# exactly one note beginning "RED ", and `bd note` only ever APPENDS -- no
# command in this kit's vocabulary removes a note -- so this count can never
# go down. bin/dispatch stamps round = max(stored, this count) + 1, which
# makes tampering the stored field self-defeating: it can only push the
# EFFECTIVE round up (parking the lane sooner), never down (looping it
# forever), because the note count puts a floor under it no actor can erase.
#
# Same fail-closed shape as beads_round and for the same reason: 0 is a
# meaningful value (no RED notes yet), so a silent 0-on-failure would read a
# backend outage as "never gone red" and let dispatch under-count the round
# exactly when tampering is most likely to go unnoticed.
beads_red_notes() { # <issue> -> count of notes starting "RED " | 0 ok | 2 parse failure | 3 bd failure
  local id="${1-}" out rc
  out="$(beads_hub show "$id" --json 2>/dev/null)"; rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'beads_red_notes: bd show %s failed (exit %s)\n' "$id" "$rc" >&2
    return 3
  fi
  printf '%s' "$out" | python3 -c '
import json,sys
try:
    d=json.load(sys.stdin)
    r=d[0] if isinstance(d,list) else d
    notes=r.get("notes") or ""
    n=sum(1 for line in notes.splitlines() if line.startswith("RED "))
    print(n)
except Exception:
    sys.exit(2)
'
  rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'beads_red_notes: could not parse bd show %s output (exit %s)\n' "$id" "$rc" >&2
    return "$rc"
  fi
}

# Scores the override experiment: one row per route, counting how each
# dispatched round ended. A round is a `DISPATCH ` note (bin/dispatch); it
# ends at the next verdict note (bin/verdict), or GREEN if the issue then
# closed GREEN, or is still pending. Reads `bd export` because `bd list
# --json` carries no notes.
beads_routes() { # -> <via>\t<model>\t<thinking>\t<green>\t<red>\t<other>\t<pending> per route | 0 ok | 2 parse failure | 3 bd failure
  local out rc
  out="$(beads_hub export 2>/dev/null)"; rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'beads_routes: bd export failed (exit %s)\n' "$rc" >&2
    return 3
  fi
  printf '%s' "$out" | python3 -c '
import json,sys
try:
    tally={}
    def hit(route,col): tally.setdefault(route,[0,0,0,0])[col]+=1
    for line in sys.stdin:
        if not line.strip(): continue
        r=json.loads(line); cur=None
        for n in (r.get("notes") or "").splitlines():
            if n.startswith("DISPATCH "):
                if cur: hit(cur,3)
                f=dict(p.split("=",1) for p in n.split()[1:] if "=" in p)
                cur=(f.get("via","?"),f.get("model","?"),f.get("thinking","?"))
            elif cur and n.split(" ")[0] in ("RED","PARKED-LIMIT","LOST"):
                hit(cur,1 if n.startswith("RED ") else 2); cur=None
        if cur:
            green=r.get("status")=="closed" and (r.get("close_reason") or "").startswith("GREEN ")
            hit(cur,0 if green else 3)
    for route in sorted(tally):
        print("\t".join(list(route)+[str(c) for c in tally[route]]))
except Exception:
    sys.exit(2)
'
  rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'beads_routes: could not parse bd export output (exit %s)\n' "$rc" >&2
    return "$rc"
  fi
}

beads_dispatchable() { # -> <id>\t<title> per dispatchable step | 0 ok | 2 parse failure | 3 bd failure
  local out rc
  out="$(beads_hub ready --json 2>/dev/null)"; rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'beads_dispatchable: bd ready failed (exit %s)\n' "$rc" >&2
    return 3
  fi
  printf '%s' "$out" | python3 -c '
import json,sys
try:
    d=json.load(sys.stdin)
    rows = d if isinstance(d,list) else d.get("issues",[])
    for r in rows:
        if r.get("status")!="open": continue
        if r.get("assignee"): continue
        print("%s\t%s" % (r.get("id",""), r.get("title","")))
except Exception:
    sys.exit(2)
'
  rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'beads_dispatchable: could not parse bd ready output (exit %s)\n' "$rc" >&2
    return "$rc"
  fi
}

# Fact 12: `bd mol ready --gated` does NOT exclude a molecule whose ready
# step is already claimed, despite its help text promising it skips
# molecules no agent has "hooked" -- measured: claiming a gate-ready step
# leaves the --gated count at 1 unless something here filters it back out.
# Without a filter the hub would dispatch the same audit on every poll.
#
# CORRECTION (Task 8, measured against disk, not assumed from this file's
# own earlier comment): the `assignee` check below is NOT inert on bd 1.3.4
# the way beads_dispatchable's analogous check is (ruling 11 is about a
# DIFFERENT call, `bd ready --json`, whose rows never carry an `assignee`
# key at all because a claimed row never reaches that list in the first
# place). `mol ready --gated`'s `ready_step`, by contrast, is exactly the
# object fact 12 says bd does NOT drop once claimed -- and once claimed,
# its `assignee` IS populated (measured: `{"ready_step":{"assignee":
# "auditor1", "status":"in_progress", ...}}`). So on this build EITHER
# line alone already suppresses a claimed step from this function's
# output; removing only `status!="open"` or only `assignee` leaves the
# dedupe working, and only removing BOTH together reproduces fact 12's
# regression (verified: test/unit/dispatch.test.sh's "gate-ready lane
# whose step is already claimed is NOT listed again" assertion stays green
# under either single-line strip and goes red only when both are gone).
# Keep both anyway: which of bd's two fields a future version actually
# honors is not this kit's call to make, and belt-and-suspenders here costs
# nothing. Task 10's monitor for this filter (beads-compose.test.sh) should
# read this note before assuming either line is the sole guard.
# RULING 17, round 2, corrected in round 3. bd's own `gate` subcommand has
# a verb for settling one manually that is a SEPARATE code path from
# `close` and skips bd's ownership check entirely (measured: the builder
# settles an auditor-claimed gate this way, rc=0, and the closer is
# recorded NOWHERE afterward -- close_reason, actor and closed_by all
# absent). This filter defeats THAT bypass and a bare `close` with no
# reason (bd's own default, the literal string "Closed"): a molecule is
# surfaced below only when its gate's close_reason ENDS WITH a valid
# counts verdict, which neither of those writes.
#
# It does NOT defeat bd's force-override flag on `close`, and round 2's
# comment here claiming the same "non-productive" shape covered that case
# too was wrong -- measured: a forced close with a forged reason ending in
# "N of M", by an actor the gate was never assigned to, succeeds in one
# command, persists verbatim, satisfies this check, and surfaces the lane
# exactly as a real verdict would -- and it is just as
# untraceable afterward (`bd history` records `Author: beads` regardless
# of `--actor`), and just as unfixable afterward (a legitimate actor's own
# `close`/`update --reason` on an already-closed issue returns rc=0 but
# silently no-ops the reason field, so a forged reason survives even an
# honest attempt to overwrite it). That is bd's own recovery surface, not
# something fixable from inside this filter, and it is named, not solved,
# in bin/lanes's header comment next to the full threat-model statement:
# this gate defends against a cooperating model improvising past its
# brief, not against an actor with direct bd or shell access.
#
# A withheld molecule is not silent: a diagnostic naming the gate id and
# the actual close_reason goes to stderr, which is where a hub polling
# `bin/lanes gated` can see it -- chosen over a separate row class because
# this function's contract is already "one row per gate-ready molecule",
# and the fields a withheld molecule has are exactly the fields that make
# it NOT one.
beads_gate_ready() { # -> <molecule>\t<step>\t<gate>\t<close_reason> | 0 ok | 2 parse failure | 3 bd failure
  local out rc bare_counts_re
  out="$(beads_hub mol ready --gated --json 2>/dev/null)"; rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'beads_gate_ready: bd mol ready --gated failed (exit %s)\n' "$rc" >&2
    return 3
  fi
  # One fact, one place: reuse BEADS_COUNTS_RE's own pattern text rather
  # than writing a second regex that could drift from it. BEADS_COUNTS_RE
  # is anchored on BOTH ends (^...$) for beads_valid_counts' own
  # full-string use; the LEADING anchor is dropped here because a gate's
  # close_reason also carries the verdict WORD before the counts (e.g.
  # "APPROVED 38 of 38") -- but the TRAILING `$` is kept and re-applied
  # below, not dropped: an unanchored search on the bare middle matched
  # unrelated prose anywhere it happened to contain "N of M" (measured:
  # "random prose mentions 3 of 5 widgets unrelated" matched before this
  # fix). What this now permits, precisely: the close_reason must END with
  # a valid count; anything at all may precede it, including nothing.
  # Deliberately NOT checked: which WORD precedes the count, or whether it
  # is even a recognizable verdict word at all. "REJECTED 1 of 1" passes
  # this filter exactly like "APPROVED 1 of 1" does -- there is no
  # polarity check anywhere in this kit. That is a decision, not an
  # oversight: this gate's CLOSURE is what means "the audit happened" (the
  # spec's reject-and-count variant of this gate, where the word itself
  # would carry meaning, is the unimplemented half -- docs/HUB.md, and this
  # task does not implement it either). The word is informational only.
  bare_counts_re="${BEADS_COUNTS_RE#^}"
  bare_counts_re="${bare_counts_re%\$}"
  printf '%s' "$out" | COUNTS_RE="${bare_counts_re}\$" python3 -c '
import json,os,re,sys
counts_re = os.environ["COUNTS_RE"]
try:
    d=json.load(sys.stdin)
    for m in (d.get("molecules") or []):
        step = m.get("ready_step") or {}
        if step.get("status")!="open": continue
        if step.get("assignee"): continue
        g = m.get("closed_gate") or {}
        reason = g.get("close_reason") or ""
        if not re.search(counts_re, reason):
            sys.stderr.write(
                "beads_gate_ready: gate %s closed with no valid counts verdict (close_reason=%r); withholding molecule %s\n"
                % (g.get("id",""), reason, m.get("molecule_id",""))
            )
            continue
        print("%s\t%s\t%s\t%s" % (m.get("molecule_id",""), step.get("id",""),
                                  g.get("id",""), reason))
except Exception:
    sys.exit(2)
'
  rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'beads_gate_ready: could not parse bd mol ready --gated output (exit %s)\n' "$rc" >&2
    return "$rc"
  fi
}

# The claim and the spawn are not atomic (spec 4.3.1): a spawn that fails
# after the hub claims leaves a step in_progress with no builder, and an LLM
# hub cannot be relied on to notice its own tool failure. Ruling 10,
# measured: a lease exists only after `bd heartbeat` runs at least once --
# `bd update --status in_progress --assignee X` alone grants NO lease, so
# lease_expires_at is simply ABSENT right after a claim, not a past
# timestamp. A no-lease row and an expired-lease row are the same fact:
# nothing is currently holding the lease. Treating "no lease" as healthy
# (as a plain `if not l: continue` would) silently drops exactly the
# spawn-failure case this function exists to catch -- the step reads as
# healthy work forever, since nothing ever heartbeats it to produce an
# expiry to compare against. Both cases are reported stale here.
#
# This is also the function where a swallowed bd failure is worst (Critical
# 2): reading "bd did not answer" as "no stuck steps" is the single worst
# false negative this design has, since making a failed spawn visible is
# this function's entire reason to exist. It gets the same fail-closed
# treatment as every other query here: bd's own exit code is captured
# before any python runs, and a whole-response parse failure is an error
# (exit 2), never silence.
#
# Round 2: a PER-ROW lease_expires_at that fails to parse gets the same
# direction of safety, one level down, inside an otherwise-successful bd
# call. The earlier `except Exception: continue` (skip the row) is the
# same bug class as Critical 2 with a timestamp-format change as its
# trigger: if bd ever changed that format, EVERY row would fail to parse,
# this function would report nothing, and the kit would claim "no stuck
# steps" forever while the suite stayed green. A false STALE is noisy and
# visible; a false healthy is silent and is exactly what this function
# exists to prevent -- the same logic as ruling 10 (a row with no usable
# lease is a row where nothing demonstrably holds it), one level lower. A
# per-row skip was also rejected for a second reason: it would let one
# malformed row hide every OTHER stale row this call could otherwise
# report. So an unparseable value is reported stale, with a diagnostic
# naming the issue id and the value, and the exit convention is
# unchanged -- bd answered, so this is not a 3; it is an anomaly that must
# surface in the output, not the exit code. Unreachable with bd's current
# format (measured: lease_expires_at is `2026-11-19T17:39:18Z`-shaped and
# always parses); exercised in the test suite with a stub `bd`.
beads_stale() { # -> <id>\t<assignee> per in_progress step with no live lease | 0 ok | 2 parse failure | 3 bd failure
  local out rc
  out="$(beads_hub list --status in_progress --json 2>/dev/null)"; rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'beads_stale: bd list --status in_progress failed (exit %s)\n' "$rc" >&2
    return 3
  fi
  printf '%s' "$out" | python3 -c '
import json,sys,datetime
now = datetime.datetime.now(datetime.timezone.utc)
try:
    d=json.load(sys.stdin)
    rows = d if isinstance(d,list) else d.get("issues",[])
    for r in rows:
        l = r.get("lease_expires_at")
        stale = False
        if not l:
            stale = True
        else:
            try:
                exp = datetime.datetime.fromisoformat(str(l).replace("Z","+00:00"))
            except Exception:
                sys.stderr.write(
                    "beads_stale: issue %s has an unparseable lease_expires_at %r; reporting stale\n"
                    % (r.get("id",""), l)
                )
                stale = True
            else:
                if exp < now:
                    stale = True
        if stale:
            print("%s\t%s" % (r.get("id",""), r.get("assignee","")))
except Exception:
    sys.exit(2)
'
  rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'beads_stale: could not parse bd list --status in_progress output (exit %s)\n' "$rc" >&2
    return "$rc"
  fi
}

beads_deferred() { # -> <id>\t<title>\t<condition> (condition empty when absent) | 0 ok | 2 parse failure | 3 bd failure
  local out rc
  out="$(beads_hub list --status deferred --json 2>/dev/null)"; rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'beads_deferred: bd list --status deferred failed (exit %s)\n' "$rc" >&2
    return 3
  fi
  printf '%s' "$out" | PREFIX="$BEADS_CONDITION_PREFIX" python3 -c '
import json,os,sys
prefix = os.environ.get("PREFIX","CONDITION:")
try:
    d=json.load(sys.stdin)
    rows = d if isinstance(d,list) else d.get("issues",[])
    for r in rows:
        cond = ""
        for line in (r.get("description") or "").splitlines():
            line = line.strip()
            if line.startswith(prefix):
                cond = line[len(prefix):].strip()
                break
        print("%s\t%s\t%s" % (r.get("id",""), r.get("title",""), cond))
except Exception:
    sys.exit(2)
'
  rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'beads_deferred: could not parse bd list --status deferred output (exit %s)\n' "$rc" >&2
    return "$rc"
  fi
}

# Every step whose metadata project_issue equals <issue>, closed ones included
# (a lane is removed after its steps close): fix rounds are separate molecules
# sharing one worktree, so a lane's files are found through this, not by name.
# Prints the stamped `brief` path of each such step; a step with no brief
# prints nothing. No matching step is a successful empty answer (0), not a
# failure -- only bd or the parser failing is. An optional second argument
# names another metadata key to print instead (lane rm asks for `report`).
beads_project_briefs() { # <project-issue> [key=brief] -> <abs path> per step | 0 ok | 2 parse failure | 3 bd failure
  local id="${1-}" key="${2:-brief}" out rc
  out="$(beads_hub list --all -n 0 --metadata-field "project_issue=$id" --json 2>/dev/null)"; rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'beads_project_briefs: bd list --metadata-field project_issue=%s failed (exit %s)\n' "$id" "$rc" >&2
    return 3
  fi
  printf '%s' "$out" | python3 -c '
import json,sys
try:
    d=json.load(sys.stdin)
    rows = d if isinstance(d,list) else d.get("issues",[])
    for r in rows:
        b = (r.get("metadata") or {}).get(sys.argv[1])
        if b:
            print(b)
except Exception:
    sys.exit(2)
' "$key"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'beads_project_briefs: could not parse bd list output for project_issue=%s (exit %s)\n' "$id" "$rc" >&2
    return "$rc"
  fi
}
