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
BEADS_VERDICTS='GREEN RED PARKED-LIMIT LOST'
BEADS_COUNTS_RE='^[0-9]+ of [0-9]+$'
BEADS_CONDITION_PREFIX='CONDITION:'
# Five rounds with escalation at four, mirroring the SDD process that built
# this kit. The owner's brief said "no endless loops".
BEADS_ROUND_CAP=5

BEADS_KIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"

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
beads_issue_status() { # <issue> -> status | empty
  beads_hub show "${1-}" --json 2>/dev/null | python3 -c '
import json,sys
try: d=json.load(sys.stdin)
except Exception: sys.exit(0)
r=d[0] if isinstance(d,list) else d
print(r.get("status",""))
'
}

beads_round() { # <issue> -> round number, 0 when unstamped
  local v
  v="$(beads_hub show "${1-}" --json 2>/dev/null | python3 -c '
import json,sys
try: d=json.load(sys.stdin)
except Exception: print(0); sys.exit(0)
r=d[0] if isinstance(d,list) else d
m=r.get("metadata") or {}
try: print(int(m.get("round",0)))
except Exception: print(0)
')"
  printf '%s\n' "${v:-0}"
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
# command's own json shape, not as the dedupe mechanism.
beads_dispatchable() { # -> <id>\t<title> per dispatchable step
  beads_hub ready --json 2>/dev/null | python3 -c '
import json,sys
try: d=json.load(sys.stdin)
except Exception: sys.exit(0)
rows = d if isinstance(d,list) else d.get("issues",[])
for r in rows:
    if r.get("status")!="open": continue
    if r.get("assignee"): continue
    print("%s\t%s" % (r.get("id",""), r.get("title","")))
'
}

# THE load-bearing filter is `status!="open"`. Fact 12: `bd mol ready
# --gated` does NOT exclude a molecule whose ready step is already claimed,
# despite its help text promising it skips molecules no agent has "hooked"
# -- measured: claiming a gate-ready step leaves the --gated count at 1
# while the step's status flips to in_progress, so the status check is what
# removes it from this list. Without it the hub would dispatch the same
# audit on every poll. The `assignee` check below is kept for the same
# reason as beads_dispatchable's (ruling 11): measured, `ready_step` carries
# no `assignee` field either, so this line is inert, never the guard.
beads_gate_ready() { # -> <molecule>\t<step>\t<gate>\t<close_reason>
  beads_hub mol ready --gated --json 2>/dev/null | python3 -c '
import json,sys
try: d=json.load(sys.stdin)
except Exception: sys.exit(0)
for m in (d.get("molecules") or []):
    step = m.get("ready_step") or {}
    if step.get("status")!="open": continue
    if step.get("assignee"): continue
    g = m.get("closed_gate") or {}
    print("%s\t%s\t%s\t%s" % (m.get("molecule_id",""), step.get("id",""),
                              g.get("id",""), g.get("close_reason","")))
'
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
beads_stale() { # -> <id>\t<assignee> per in_progress step with no live lease
  beads_hub list --status in_progress --json 2>/dev/null | python3 -c '
import json,sys,datetime
now = datetime.datetime.now(datetime.timezone.utc)
try: d=json.load(sys.stdin)
except Exception: sys.exit(0)
rows = d if isinstance(d,list) else d.get("issues",[])
for r in rows:
    l = r.get("lease_expires_at")
    stale = False
    if not l:
        stale = True
    else:
        try: exp = datetime.datetime.fromisoformat(str(l).replace("Z","+00:00"))
        except Exception: exp = None
        if exp is not None and exp < now:
            stale = True
    if stale:
        print("%s\t%s" % (r.get("id",""), r.get("assignee","")))
'
}

beads_deferred() { # -> <id>\t<title>\t<condition>  (condition empty when absent)
  beads_hub list --status deferred --json 2>/dev/null | \
  PREFIX="$BEADS_CONDITION_PREFIX" python3 -c '
import json,os,sys
prefix = os.environ.get("PREFIX","CONDITION:")
try: d=json.load(sys.stdin)
except Exception: sys.exit(0)
rows = d if isinstance(d,list) else d.get("issues",[])
for r in rows:
    cond = ""
    for line in (r.get("description") or "").splitlines():
        line = line.strip()
        if line.startswith(prefix):
            cond = line[len(prefix):].strip()
            break
    print("%s\t%s\t%s" % (r.get("id",""), r.get("title",""), cond))
'
}
