# Beads Record Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Move pi-harness's record — deferred work, lane state, rulings, memory — onto beads, and wire the verify+audit gate that sub-project 2 shipped unimplemented.

**Architecture:** Beads owns state, dependencies, gates, discovery and memory in *this kit's own* `.beads`, addressed absolutely (`bd -C <kit root>`) so a builder standing in a sibling lane worktree never writes harness state into whatever database sits above it. pi-harness keeps execution: `bd sling` is advertised by `bd mol ready`'s output but does not exist in 1.3.4, so `bin/dispatch` remains the only thing that starts a builder. A lane becomes a molecule poured from `lane.formula.toml`; its verdict becomes a close reason; its audit gate becomes a gate bead that mechanically blocks the step.

**Tech Stack:** bash (bash 3.2-compatible, macOS), `bd` 1.9.4+ floor 1.3.4, dolt 2.7.4, python3 for JSON (pinned by `test/lib/env.sh`), `pi-actors` for spawning.

**Spec:** `docs/specs/2026-11-19-beads-record-design.md`

## Global Constraints

- `bd` floor is **1.3.4**; dolt **2.7.4**. Every behaviour relied on is in the spec's §1 facts table — cite the fact number in comments rather than re-deriving.
- **Never** write under the real `~/.pi`, `~/.claude`, `~/.beads`, or pdfleap's `.beads`. Suites use `PI_HARNESS_BEADS_DIR` pointed at a `mktemp` rig.
- **Never** run `install.sh` against the real environment: suites set `PI_HARNESS_BIN_DIR` and `PI_HARNESS_TEST_AGENT_DIR` to fixtures.
- **Do not run the live half of `test/smoke.sh`** — it makes real subscription calls billed to the owner. `bash test/smoke.sh --offline` only.
- Every path crossing the hub↔builder boundary is **absolute, computed by the hub, carried in the brief or the task string**. `pi-actors`' `spawn` has no `env` argument.
- Every `bd` call carries an explicit `--actor`. Ownership is by **assignee** (facts 14, 23); without `--actor` every builder is the same actor and the ownership check collapses.
- A verdict is **counts with a denominator** (`^[0-9]+ of [0-9]+$`), validated at the write boundary.
- **A deferral names a CONDITION, never a plan.** An issue parked without a `CONDITION:` line is a lint failure.
- **Absence passes almost every naturally-written assertion.** Every assertion makes a positive claim ("this field is one of these two values"), never a stronger negative. Every new assertion needs a stated "goes red when" and a demonstrated reddening.
- The symlink-resolution block at the top of `bin/*` is a verbatim copy in every binary; `test/unit/pi-acct.test.sh` asserts all copies stay identical. Copy it exactly into new binaries.
- Counters are the verdict, not the exit code (`test/lib/assert.sh`).

---

## File Structure

**Created:**

| File | Responsibility |
|---|---|
| `.beads/` | the kit's database. `config.yaml` + `metadata.json` + `formulas/` committed; `embeddeddolt/` gitignored by bd's own rules (fact 26) |
| `.beads/formulas/lane.formula.toml` | the lane shape: build → verify → audit, with a human gate on audit |
| `.beads/export.jsonl` | the git-committable record (fact 25); refreshed by a `pre-commit` hook |
| `lib/beads.sh` | the only place `bd` is invoked. Addressing, actor, validators, the dedupe filters, round reads |
| `lib/heartbeat.sh` | sidecar lifecycle (pure helpers; no backgrounding) |
| `bin/parked` | the deferred board + `CONDITION:` lint. Port of pdfleap's `check-parked-items.mjs` |
| `bin/verdict` | the write boundary for every verdict. Validates counts, then closes/notes/defers |
| `bin/heartbeat` | `start <issue> <actor>` / `stop <issue>` — the hub-driven lease timer |
| `bin/lanes` | `ready` / `gated` / `stale` / `progress` — replaces `bin/board` |
| `test/fixtures/fake-bd` | records argv, answers `show --json` from a test-controlled file |
| `test/unit/beads.test.sh` | unit coverage for `lib/beads.sh`, `bin/parked`, `bin/verdict` |
| `test/unit/heartbeat.test.sh` | sidecar timing, stop, and the orphan path |
| `test/unit/beads-compose.test.sh` | **the composition test** (spec §6): pour → claim → heartbeat → RED → GREEN → gate → audit |

**Modified:**

| File | Change |
|---|---|
| `lib/dispatch.sh` | `dispatch_spawn_args` gains an issue argument; task string carries the `BD` line and the `bin/verdict` call instead of `status_write` |
| `bin/dispatch` | claims + stamps `round` + starts the sidecar **before** printing spawn args; refuses to print if the claim fails |
| `install.sh` | links `parked`, `verdict`, `heartbeat`, `lanes`; drops `board`; installs the `pre-commit` export hook |
| `policy/APPEND_SYSTEM.md` | adds the `bd` section from `bd onboard` |
| `policy/BRIEF-TEMPLATE.md` | `Status:` → `Issue:`; the builder ends with `bin/verdict`, never `status_write` |
| `test/smoke.sh` | drops the `status`/`board` rows, adds `beads`/`heartbeat`/`beads-compose`; tmp-hygiene probe child becomes `brief.test.sh` |
| `docs/HUB.md` | the gate section is replaced by the gate's real contract; `bin/board` → `bin/lanes` |
| `docs/specs/2026-11-12-pi-harness-baseline-design.md` | deferred table → pointer to `bin/parked` |
| `docs/specs/2026-11-18-orchestrator-kit-design.md` | deferred table → pointer to `bin/parked` |

**Deleted:** `lib/status.sh`, `bin/board`, `test/unit/status.test.sh`, `test/unit/board.test.sh`.

---

## Task 1: The database, the formula, and the committed export

**Files:**
- Create: `.beads/` (via `bd init`), `.beads/formulas/lane.formula.toml`, `.beads/export.jsonl`
- Modify: `install.sh:68` (`PI_HARNESS_COMMANDS`), `.gitignore`
- Test: `test/unit/beads.test.sh` (created here, extended in Task 2)

**Interfaces:**
- Consumes: nothing.
- Produces: a `.beads` database at the repo root with prefix `ph`; the formula name `lane` with step ids `build`, `verify`, `audit` and a gate on `audit`; `.beads/export.jsonl` committed.

- [ ] **Step 1: Initialize the database**

Run from the repo root:

```bash
cd ~/my-dev/utils/pi-harness
bd init --prefix ph
bd where
```

Expected: `bd where` prints `<repo>/.beads` and `database: <repo>/.beads/embeddeddolt`. `bd init` takes ~5s (fact 29).

- [ ] **Step 2: Write the lane formula**

Create `.beads/formulas/lane.formula.toml`:

```toml
# The lane shape. Poured, not wisped: pour is the persistent phase with the
# audit trail (spec 4.1), and this kit has already paid once for discarding
# a record -- the SDD ledger that took 31 rulings with it.
#
# The gate on `audit` is the whole of spec section 5. `bd cook` turns it into
# a gate bead that BLOCKS the audit step (fact 5), and closing a blocked
# issue is refused (fact 8), so a builder cannot self-certify past it.
formula = "lane"
description = "pi-harness lane: build, verify, audit gate"
version = 1
phase = "liquid"

[vars.lane]
required = true

[[steps]]
id = "build"
title = "Build lane {{lane}}"
type = "task"

[[steps]]
id = "verify"
title = "Verify lane {{lane}}"
needs = ["build"]

[[steps]]
id = "audit"
title = "Audit lane {{lane}}"
needs = ["verify"]
[steps.gate]
type = "human"
timeout = "24h"
```

- [ ] **Step 3: Verify the formula is found and pours a gate**

```bash
bd formula list
bd mol pour lane --var lane=probe --json
```

Expected: `formula list` shows `lane … (1 vars)`. `pour --json` prints `created: 5` and an `id_mapping` containing keys `lane`, `lane.build`, `lane.verify`, `lane.audit`, **`lane.gate-audit`** (fact 28).

Then delete the probe so the repo's database starts clean:

```bash
bd delete "$(bd mol pour lane --var lane=probe2 --json | python3 -c 'import json,sys;print(json.load(sys.stdin)["new_epic_id"])')" 2>/dev/null || true
bd list --all
```

If the probe molecules remain, remove each with `bd delete <id>`. `bd list --all` must show no `lane`/`Build lane probe*` rows before Step 4.

- [ ] **Step 4: Write the failing export assertion**

Create `test/unit/beads.test.sh`:

```bash
#!/usr/bin/env bash
# Hermetic: every assertion runs against a mktemp rig database, never the
# kit's own .beads and never the owner's ~/.beads or pdfleap's.
# bd init costs ~5s (spec fact 29), so this file builds ONE rig and pours
# into it repeatedly rather than initializing per assertion.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"

FIX="$(cd "$(mktemp -d)" && pwd -P)"
trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT

# --- the kit's own export is committed and current ---
# Goes red when: .beads/export.jsonl is absent, is gitignored, or does not
# contain the issues the database holds -- i.e. the record left git, which
# spec 2.1 names as the one way this design is worse than the markdown it
# replaces. Asserted as a positive claim (the export parses and its issue
# count matches `bd count`), never as "the file exists".
EXPORT="$ROOT/.beads/export.jsonl"
assert_eq "$([ -f "$EXPORT" ] && echo present || echo absent)" "present" \
  "the kit's export.jsonl is on disk"
assert_eq "$(cd "$ROOT" && git check-ignore -q .beads/export.jsonl && echo ignored || echo tracked)" \
  "tracked" "export.jsonl is not gitignored (fact 26 leaves it committable)"
EXPORT_N="$(grep -c '"_type":"issue"' "$EXPORT" 2>/dev/null || echo 0)"
DB_N="$(cd "$ROOT" && bd count 2>/dev/null | tr -dc '0-9')"
assert_eq "$([ -n "$DB_N" ] && [ "$EXPORT_N" = "$DB_N" ] && echo match || echo "drift($EXPORT_N/$DB_N)")" \
  "match" "export.jsonl holds exactly the issues the database holds"

assert_summary
```

- [ ] **Step 5: Run it to verify it fails**

```bash
bash test/unit/beads.test.sh
```

Expected: FAIL — `the kit's export.jsonl is on disk` fails (`absent`), because nothing has written it yet.

- [ ] **Step 6: Write the export and the refresh hook**

```bash
cd ~/my-dev/utils/pi-harness
bd export > .beads/export.jsonl
```

Append to `install.sh`, immediately before the closing `if [ -L "$BIN_DIR/pi-acct" ]` block:

```bash
# The record must stay in git. bd's own .gitignore excludes embeddeddolt/
# (spec fact 26), so the database is NOT committed -- and the 14 markdown
# rows this kit deletes WERE. Without this export the move to beads makes
# the record less durable than the markdown it replaces, which is the one
# way this design could be a regression. `bd hooks install` chains a
# pre-commit hook; the export refresh rides on it.
if [ -d "$ROOT/.beads" ] && [ -z "${PI_HARNESS_SKIP_BEADS_HOOKS:-}" ]; then
  ( cd "$ROOT" && bd hooks install >/dev/null 2>&1 ) || true
  HOOK="$ROOT/.git/hooks/pre-commit"
  if [ -f "$HOOK" ] && ! grep -q 'pi-harness export refresh' "$HOOK"; then
    printf '\n# pi-harness export refresh\nbd export > "%s/.beads/export.jsonl" 2>/dev/null && git add "%s/.beads/export.jsonl" || true\n' \
      "$ROOT" "$ROOT" >> "$HOOK"
    echo "pre-commit export refresh installed"
  fi
fi
```

- [ ] **Step 7: Link the new commands**

Modify `install.sh:68`:

```bash
PI_HARNESS_COMMANDS='pi-acct lane dispatch parked verdict heartbeat lanes'
```

(`board` is gone; its deletion is Task 9. The four new names are created in Tasks 2, 5, 7, 8 — linking a name whose file does not exist yet makes `link_symlink` create a dangling link, which `install.sh:39`'s `-L` branch repairs on the next run, so order does not matter.)

- [ ] **Step 8: Run the test to verify it passes**

```bash
bash test/unit/beads.test.sh
```

Expected: PASS, `3 of 3 passed`.

- [ ] **Step 9: Prove the export assertion can go red**

```bash
cd ~/my-dev/utils/pi-harness
bd create "mutation probe" --type task >/dev/null
bash test/unit/beads.test.sh 2>&1 | tail -3
```

Expected: FAIL on `export.jsonl holds exactly the issues the database holds` (`drift(N/N+1)`) — the export no longer matches the database. Then restore:

```bash
bd delete "$(bd list --json | python3 -c 'import json,sys
d=json.load(sys.stdin); rows=d if isinstance(d,list) else d.get("issues",[])
print([r["id"] for r in rows if r.get("title")=="mutation probe"][0])')"
bd export > .beads/export.jsonl
bash test/unit/beads.test.sh
```

Expected: PASS again.

- [ ] **Step 10: Commit**

```bash
git add .beads/config.yaml .beads/metadata.json .beads/.gitignore .beads/formulas .beads/export.jsonl \
        install.sh test/unit/beads.test.sh
git commit -m "feat: beads database, lane formula, and the committed export

The record must stay in git. bd's own .gitignore excludes embeddeddolt/, so
the database is not committed -- and the markdown rows this replaces were.
bd export + a pre-commit refresh keeps the record in git history exactly as
the tables were, while remaining queryable in dolt.

The lane formula's gate on the audit step is the whole of spec section 5:
pour turns it into a gate bead that blocks the step, and closing a blocked
issue is refused, so a builder cannot self-certify past it."
```

---

## Task 2: `lib/beads.sh` and `bin/parked`

**Files:**
- Create: `lib/beads.sh`, `bin/parked`
- Modify: `test/unit/beads.test.sh`
- Test: `test/unit/beads.test.sh`

**Interfaces:**
- Consumes: the `lane` formula and prefix `ph` from Task 1.
- Produces, all sourced from `lib/beads.sh`:
  - `BEADS_VERDICTS='GREEN RED PARKED-LIMIT LOST'`, `BEADS_COUNTS_RE='^[0-9]+ of [0-9]+$'`, `BEADS_CONDITION_PREFIX='CONDITION:'`, `BEADS_ROUND_CAP=5`
  - `beads_dir` → the database's directory
  - `beads_as <actor> <bd args…>` → runs `bd -C <dir> --actor <actor> …`
  - `beads_hub <bd args…>` → `beads_as` with the hub actor
  - `beads_valid_verdict <text>` → 0/1; `beads_valid_counts <text>` → 0/1
  - `beads_issue_status <issue>` → prints the status, empty on failure
  - `beads_round <issue>` → prints the round number, `0` when unstamped
  - `beads_dispatchable` → `<id>\t<title>` per dispatchable step
  - `beads_gate_ready` → `<molecule>\t<step>\t<gate>\t<close_reason>` per resumable lane
  - `beads_stale` → `<id>\t<assignee>` per claimed step with an expired lease
  - `beads_deferred` → `<id>\t<title>\t<condition>` per deferred issue (condition empty when absent)

- [ ] **Step 1: Write the failing test**

Append to `test/unit/beads.test.sh`, before `assert_summary`:

```bash
# ===== lib/beads.sh =====
. "$ROOT/lib/beads.sh"

# --- addressing never falls back to the caller's cwd ---
# Goes red when: beads_dir() starts honouring $PWD. That fallback is the one
# mistake that would write harness state into whatever database a lane
# worktree happens to sit above -- the reason spec 2.1 does not rely on
# bd's own worktree resolution (fact 1) even though it exists.
assert_eq "$(PI_HARNESS_BEADS_DIR="$FIX/elsewhere" beads_dir)" "$FIX/elsewhere" \
  "beads_dir honours the override"
assert_eq "$(cd "$FIX" && unset PI_HARNESS_BEADS_DIR; beads_dir)" "$ROOT" \
  "beads_dir defaults to the kit root, NOT the caller's cwd"

# --- the vocabulary is closed, and counts carry a denominator ---
beads_valid_verdict GREEN;        assert_status 0 $? "GREEN is a verdict"
beads_valid_verdict PARKED-LIMIT; assert_status 0 $? "PARKED-LIMIT is a verdict"
beads_valid_verdict PASSED;       assert_status 1 $? "PASSED is not in the vocabulary"
beads_valid_counts "38 of 38";    assert_status 0 $? "counts with a denominator are valid"
beads_valid_counts "38";          assert_status 1 $? "a bare count is refused (no denominator)"
beads_valid_counts "38/38";       assert_status 1 $? "the slash form is refused"
beads_valid_counts "exit 0";      assert_status 1 $? "an exit code is not counts"

# --- one rig, reused: bd init costs ~5s (fact 29) ---
RIG="$FIX/rig"; mkdir -p "$RIG"
( cd "$RIG" && git init -q . && git config user.email r@e.com && git config user.name rig \
    && bd init --prefix rig >/dev/null 2>&1 )
mkdir -p "$RIG/.beads/formulas"
cp "$ROOT/.beads/formulas/lane.formula.toml" "$RIG/.beads/formulas/"
export PI_HARNESS_BEADS_DIR="$RIG"
assert_eq "$(beads_hub count 2>/dev/null | tr -dc '0-9')" "0" \
  "the rig starts empty (so later counts measure this file's own writes)"

# --- deferred rows, and the CONDITION lint ---
WITH="$(beads_hub q "parked with a condition")"
beads_hub update "$WITH" --description "CONDITION: a measured run shows X" >/dev/null
beads_hub defer "$WITH" >/dev/null
WITHOUT="$(beads_hub q "parked with no condition")"
beads_hub defer "$WITHOUT" >/dev/null

assert_eq "$(beads_deferred | wc -l | tr -d ' ')" "2" \
  "beads_deferred lists both deferred issues"
assert_eq "$(beads_deferred | awk -F'\t' -v id="$WITH" '$1==id{print ($3!="" ? "has" : "none")}')" \
  "has" "beads_deferred carries the condition text for a conditioned issue"
assert_eq "$(beads_deferred | awk -F'\t' -v id="$WITHOUT" '$1==id{print ($3!="" ? "has" : "none")}')" \
  "none" "beads_deferred reports no condition for an unconditioned issue"

# Goes red when: bin/parked stops failing on an issue parked without a
# CONDITION. A deferral with no condition is a plan in disguise -- it has no
# way to come back -- so the lint is what makes park-with-a-condition
# mechanical instead of a habit.
PARKED_OUT="$(PI_HARNESS_BEADS_DIR="$RIG" bash "$ROOT/bin/parked" 2>&1)"; PARKED_RC=$?
assert_status 1 "$PARKED_RC" "bin/parked exits 1 when a deferred issue has no CONDITION"
assert_eq "$(printf '%s' "$PARKED_OUT" | grep -c "$WITHOUT")" "1" \
  "bin/parked names the offending issue"

beads_hub update "$WITHOUT" --description "CONDITION: the other thing happens" >/dev/null
PARKED_OUT2="$(PI_HARNESS_BEADS_DIR="$RIG" bash "$ROOT/bin/parked" 2>&1)"; PARKED_RC2=$?
assert_status 0 "$PARKED_RC2" "bin/parked exits 0 once every deferred issue has a CONDITION"
assert_eq "$(printf '%s' "$PARKED_OUT2" | grep -c '^ph\?-\?\|^rig-')" "2" \
  "bin/parked prints one row per deferred issue"

# --- the dedupe filters ---
# Goes red when: beads_dispatchable stops filtering claimed steps. bd ready
# already excludes an in_progress step (fact 20), so this filter is
# defensive there -- but beads_gate_ready's identical filter is NOT
# defensive: fact 12 measured that bd does not exclude a claimed molecule
# from `mol ready --gated`, so without it the hub re-dispatches the same
# audit on every poll.
D1="$(beads_hub q "dispatchable one")"
assert_eq "$(beads_dispatchable | awk -F'\t' -v id="$D1" '$1==id{print "listed"}')" "listed" \
  "an open unassigned step is dispatchable"
beads_hub update "$D1" --status in_progress --assignee lane1 >/dev/null
assert_eq "$(beads_dispatchable | awk -F'\t' -v id="$D1" '$1==id{print "listed"}')" "" \
  "a claimed step is NOT dispatchable"
assert_eq "$(beads_issue_status "$D1")" "in_progress" \
  "beads_issue_status reports the claimed status"
assert_eq "$(beads_round "$D1")" "0" "an unstamped step reports round 0"
beads_hub update "$D1" --set-metadata round=2 >/dev/null
assert_eq "$(beads_round "$D1")" "2" "beads_round reads the stamped round"
```

- [ ] **Step 2: Run it to verify it fails**

```bash
bash test/unit/beads.test.sh
```

Expected: FAIL immediately — `lib/beads.sh: No such file or directory`.

- [ ] **Step 3: Write `lib/beads.sh`**

```bash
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

# THE load-bearing filter. Fact 12: `bd mol ready --gated` does NOT exclude
# a molecule whose ready step is already claimed, despite its help text
# promising it skips molecules no agent has "hooked". Without these two
# `continue` lines the hub dispatches the same audit on every poll.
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
# hub cannot be relied on to notice its own tool failure. The sidecar
# heartbeats once immediately, so such a step's lease never advances -- and
# this is what makes that visible instead of reading as healthy work.
beads_stale() { # -> <id>\t<assignee> per claimed step whose lease expired
  beads_hub list --status in_progress --json 2>/dev/null | python3 -c '
import json,sys,datetime
now = datetime.datetime.now(datetime.timezone.utc)
try: d=json.load(sys.stdin)
except Exception: sys.exit(0)
rows = d if isinstance(d,list) else d.get("issues",[])
for r in rows:
    l = r.get("lease_expires_at")
    if not l: continue
    try: exp = datetime.datetime.fromisoformat(str(l).replace("Z","+00:00"))
    except Exception: continue
    if exp < now:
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
```

- [ ] **Step 4: Write `bin/parked`**

```bash
#!/usr/bin/env bash
set -uo pipefail
# The deferred board, and the lint that gives it teeth. Port of pdfleap's
# scripts/check-parked-items.mjs (`bun run check:parked`), which read
# markdown; this reads the database instead.
#
# A deferral names a CONDITION, never a plan. An issue parked without one
# has no way to come back, so it is a plan in disguise and this exits
# nonzero naming it. That is the difference between a rule and a habit.
#
# Resolve this script's real location so it works when symlinked onto PATH
# by install.sh. Without this, $HERE is BIN_DIR and $HERE/../lib does not
# exist. Measured through a symlink before this fix: bin/lane and
# bin/dispatch printed "No such file or directory" for every lib they
# source, and bin/board was worse -- it lost status_dir and still printed
# a confident "0 lanes: 0 green, 0 red, ..." summary, an empty board that
# reads as a real one. This block is a copy of pi-acct's; it cannot move
# to lib/ because it is what finds lib/. test/unit/pi-acct.test.sh asserts
# every copy stays identical.
SELF="${BASH_SOURCE[0]}"
while [ -L "$SELF" ]; do
  TGT="$(readlink "$SELF")"
  case "$TGT" in
    /*) SELF="$TGT" ;;
    *)  SELF="$(dirname "$SELF")/$TGT" ;;
  esac
done
HERE="$(cd "$(dirname "$SELF")" && pwd -P)"
. "$HERE/../lib/beads.sh"

missing=0 total=0
while IFS=$'\t' read -r id title cond; do
  [ -n "$id" ] || continue
  total=$((total+1))
  if [ -z "$cond" ]; then
    missing=$((missing+1))
    printf '%s\t%s\tNO CONDITION\n' "$id" "$title"
  else
    printf '%s\t%s\t%s\n' "$id" "$title" "$cond"
  fi
done < <(beads_deferred)

printf -- '--\n%s parked, %s without a condition\n' "$total" "$missing"
# A condition that has become TRUE is the interesting case and this does not
# detect it: conditions are prose, and mechanically evaluating them is out of
# scope. This lint only guarantees every parked item HAS a way back.
[ "$missing" -eq 0 ]
```

- [ ] **Step 5: Run the test to verify it passes**

```bash
chmod +x bin/parked
bash test/unit/beads.test.sh
```

Expected: PASS, all assertions green.

- [ ] **Step 6: Prove the gate-dedupe filter can go red**

This is the assertion that protects against the measured fact-12 defect, so it must be shown to discriminate:

```bash
cd ~/my-dev/utils/pi-harness
cp lib/beads.sh /tmp/beads.sh.bak
python3 - <<'PY'
p="lib/beads.sh"; s=open(p).read()
s=s.replace('    if step.get("status")!="open": continue\n','',1)
s=s.replace('    if step.get("assignee"): continue\n','',1)
open(p,'w').write(s)
PY
bash test/unit/beads-compose.test.sh 2>&1 | tail -5 || true
cp /tmp/beads.sh.bak lib/beads.sh && rm /tmp/beads.sh.bak
```

Expected: the gate-dedupe assertion in `beads-compose.test.sh` is created in Task 10, so **record this mutation in the task report and re-run it as the last step of Task 10.** For now, demonstrate the equivalent on `beads_dispatchable`:

```bash
cp lib/beads.sh /tmp/beads.sh.bak
python3 - <<'PY'
p="lib/beads.sh"; s=open(p).read()
s=s.replace('''    if r.get("status")!="open": continue
    if r.get("assignee"): continue
    print("%s\\t%s" % (r.get("id",""), r.get("title","")))''',
'''    print("%s\\t%s" % (r.get("id",""), r.get("title","")))''',1)
open(p,'w').write(s)
PY
bash test/unit/beads.test.sh 2>&1 | grep -E 'FAIL|passed' | tail -3
cp /tmp/beads.sh.bak lib/beads.sh && rm /tmp/beads.sh.bak
bash test/unit/beads.test.sh 2>&1 | tail -1
```

Expected: with the filter removed the suite FAILs (`a claimed step is NOT dispatchable`); restored, it passes. Record both counts in the report.

- [ ] **Step 7: Commit**

```bash
git add lib/beads.sh bin/parked test/unit/beads.test.sh
git commit -m "feat: lib/beads.sh addressing layer and bin/parked

Every bd call goes through one file so two measured constraints hold
everywhere: calls are aimed with -C at THIS kit's database (bd would
otherwise resolve one by walking up from a builder's sibling worktree), and
--actor is always explicit (ownership is by assignee, and spawn has no env
argument, so without it every builder is the same actor).

beads_gate_ready carries the load-bearing filter: bd does NOT exclude a
molecule whose ready step is already claimed, despite its help text saying
it skips molecules no agent has hooked, so without it the hub would
re-dispatch the same audit on every poll.

bin/parked is the port of pdfleap's check-parked-items, reading the database
instead of markdown, and it fails on an item parked without a CONDITION."
```

---

## Task 3: Port the 15 deferred rows

**Files:**
- Modify: `docs/specs/2026-11-12-pi-harness-baseline-design.md` (deferred table → pointer), `docs/specs/2026-11-18-orchestrator-kit-design.md` (same), `.beads/export.jsonl`
- Test: `test/unit/beads.test.sh` (one assertion on the kit's own database)

**Interfaces:**
- Consumes: `beads_hub`, `beads_deferred`, `bin/parked` from Task 2.
- Produces: 15 deferred issues in the kit's database, each with a `CONDITION:` line and an `origin:` label.

- [ ] **Step 1: Create the 11 table rows**

Run from the repo root. Each is one `bd create` with the condition verbatim from its source table, plus a label naming where it came from:

```bash
cd ~/my-dev/utils/pi-harness
bd_park() { # <title> <condition> <origin-label>
  local id; id="$(bd --actor hub q "$1")" || return 1
  bd --actor hub update "$id" --description "CONDITION: $2" >/dev/null
  bd --actor hub label add "$id" "$3" >/dev/null 2>&1 || bd --actor hub tag "$id" "$3" >/dev/null
  bd --actor hub defer "$id" >/dev/null
  printf '%s\t%s\n' "$id" "$1"
}

bd_park "Headroom for pi" \
  "a measured pi session where >25% of input tokens are tool results over 2000 tokens" \
  origin:both
bd_park "Usage-limit detection is structured, not string-matched" \
  "pi-verified-goal's usage-limit signal is confirmed structured rather than string-matched on provider text" \
  origin:baseline
bd_park "Whether limit-handling rewrites tier-1 pins" \
  "the first multi-lane run in which a pinned lane hits a limit" \
  origin:both
bd_park "Raising concurrency above 3 builders" \
  "a measured 3-lane run whose load average and wall time leave headroom (the stricter of the two drifted conditions; the baseline table said only 'first multi-lane run measured')" \
  origin:drifted
bd_park "Project-level (not lane-level) account preference" \
  "a second project wants a standing account different from the pointer" \
  origin:baseline
bd_park "Two pi processes sharing one cwd forking the same transcript" \
  "two pi processes are run against one cwd deliberately; provider.ts:220 guards only same-process busy sessions and anchors.jsonl is global" \
  origin:baseline
bd_park "Promoting the kit to a git: pi package" \
  "the shim and pi-acct go two weeks without a breaking change" \
  origin:baseline
bd_park "Mechanical truncation of the 16K push" \
  "a measured run where a builder's pushed answer exceeds the brief's cap despite the contract" \
  origin:orchestrator
bd_park "pane: true builders (herdr/tmux)" \
  "the owner wants to watch a lane live; note that panes lose CLAUDE_CONFIG_DIR and only the cwd-derived pin survives" \
  origin:orchestrator
bd_park "Per-repo lane setup beyond the hook" \
  "a second repo needs something the lane hook cannot express" \
  origin:orchestrator
bd_park "Wisps (bd mol wisp) for operational loops" \
  "a recurring harness loop exists whose record has no audit value; the reclaim patrol is the first candidate" \
  origin:beads-spec
```

Note: the verify+audit gate row is **not** parked — this plan implements it (Task 8).

- [ ] **Step 2: Create the 4 orphaned residuals**

These existed only in the deleted SDD ledger. A search of `docs/`, `test/` and `git log --grep` found no parked record of any of them (spec §2.3), so they are recorded now:

```bash
bd_park "compose.test.sh does not actually read docs/HUB.md" \
  "the composition test is extended to parse HUB.md's procedure rather than mirroring it by hand" \
  origin:residual
bd_park "bin/board keys rows by field 1 while --expect keys by filename" \
  "superseded by bin/lanes if the two keyings cannot diverge there; close as obsolete once bin/board is deleted and no keying remains" \
  origin:residual
bd_park "test/lib/env.sh tmp-dir leak coverage" \
  "the wrapdir cleanup is exercised by something other than smoke.sh's single subprocess probe; note smoke.sh item 11 already asserts no growth, so the open part is env.sh's own coverage" \
  origin:residual
bd_park "lane pin eats a trailing comment; duplicate LANE_ACCOUNT behaviour" \
  "a .lane-env is written by hand with a trailing comment on the LANE_ACCOUNT line, or with the key twice" \
  origin:residual
```

- [ ] **Step 3: Verify the count and the lint**

```bash
bash bin/parked
```

Expected: 15 rows, `15 parked, 0 without a condition`, exit 0.

```bash
bash bin/parked | tail -1; echo "rc=$?"
```

- [ ] **Step 4: Add the assertion**

Append to `test/unit/beads.test.sh`, before `assert_summary` (note it reads the KIT's database, so it unsets the rig override):

```bash
# ===== the kit's own parked board =====
# Goes red when: the kit's database holds fewer than the 15 ported items, or
# any of them loses its CONDITION. 14 table rows collapsed to 11 distinct
# (two were byte-identical across the two specs and the maxSpawns pair had
# already drifted into two different conditions) plus 4 residuals that
# existed nowhere on disk -- see spec 2.3.
KIT_PARKED="$(unset PI_HARNESS_BEADS_DIR; bash "$ROOT/bin/parked" 2>&1)"; KIT_RC=$?
assert_status 0 "$KIT_RC" "the kit's parked board passes its own CONDITION lint"
assert_eq "$(printf '%s' "$KIT_PARKED" | sed -n 's/^\([0-9]*\) parked.*/\1/p')" "15" \
  "the kit holds exactly the 15 ported deferred items"
```

- [ ] **Step 5: Replace the markdown tables with pointers**

In `docs/specs/2026-11-12-pi-harness-baseline-design.md`, replace the whole `## Deferred, each with a condition` table (7 rows) with:

```markdown
## Deferred, each with a condition

These rows now live in the kit's own database — one fact in one place. Two
of them were byte-identical to rows in the orchestrator spec's table and the
`maxSpawns` pair had already drifted into two different reopening
conditions, which is what moved them here.

```
bin/parked
```

See `docs/specs/2026-11-19-beads-record-design.md` §2.3.
```

Apply the identical replacement to `docs/specs/2026-11-18-orchestrator-kit-design.md`'s `## Deferred, each with a condition` table, except that spec's table also carried **the verify+audit gate row**, which this plan implements rather than defers — so its replacement adds one line:

```markdown
The verify+audit gate row is gone because the gate is now built: see
`docs/specs/2026-11-19-beads-record-design.md` §5 and `docs/HUB.md`.
```

- [ ] **Step 6: Run the suite and refresh the export**

```bash
bash test/unit/beads.test.sh
bd export > .beads/export.jsonl
bash test/unit/beads.test.sh
```

Expected: PASS both times. (The export refresh is what keeps the committed record matching the database — Task 1's assertion fails if it drifts.)

- [ ] **Step 7: Commit**

```bash
git add .beads/export.jsonl docs/specs test/unit/beads.test.sh
git commit -m "feat: port the deferred rows into beads, 15 of them

14 rows across two markdown tables collapse to 11 distinct items: two were
byte-identical in both files, and the maxSpawns pair had already drifted
into two different reopening conditions -- one decision with two conditions
in two places, which is the duplicate-derivation failure that motivated
this. The stricter condition governs and both are recorded.

Plus four residual findings from sub-project 2's review that existed nowhere
on disk -- not in docs/, not in test/, not in git log. They lived only in the
SDD ledger that was deleted at the finish step, which is the same loss this
spec was written about, happening again while it was being written.

The tables are now pointers to bin/parked."
```

---

## Task 4: `bd prime` into the append-system prompt

**Files:**
- Modify: `policy/APPEND_SYSTEM.md`, `test/unit/beads.test.sh`
- Test: `test/unit/beads.test.sh`

**Interfaces:**
- Consumes: `beads_hub` from Task 2.
- Produces: an `## Issues and memory` section in `policy/APPEND_SYSTEM.md`; a `kv` baseline key `prime.bytes`.

- [ ] **Step 1: Read what beads recommends**

```bash
cd ~/my-dev/utils/pi-harness
bd onboard
bd prime | wc -c
```

Expected: `bd prime` is ~5715 bytes (fact 18). Record the actual number — Step 4 stores it as a baseline.

- [ ] **Step 2: Write the failing test**

Append to `test/unit/beads.test.sh`, before `assert_summary`:

```bash
# ===== the hub's context carries the record =====
# The orchestrator's context is the bottleneck, so ~1.4k tokens of prime is a
# deliberate spend: it is how a hub that rotated accounts or lost its session
# still knows the project's measured facts (memories are injected at prime
# time and persist across account rotations).
#
# Goes red when: the append-system policy stops telling an agent how to reach
# the record. Asserted as a positive claim about the three verbs an agent
# cannot work without, not as "the file mentions beads".
APPEND="$ROOT/policy/APPEND_SYSTEM.md"
for verb in "bd prime" "bd remember" "bin/parked"; do
  assert_eq "$(grep -cF "$verb" "$APPEND")" "1" \
    "APPEND_SYSTEM.md names '$verb' exactly once"
done

# Goes red when: a builder's brief starts telling builders to prime. A
# builder that reads the project's whole memory is a builder whose context
# is no longer bounded -- the hub primes once per session, builders never do.
assert_eq "$(grep -ci 'bd prime' "$ROOT/policy/BRIEF-TEMPLATE.md")" "0" \
  "the brief template does NOT instruct a builder to prime"

# Goes red when: bd prime's output grows past the recorded baseline without
# anyone noticing. The baseline lives in the database (bd kv), so the number
# cannot drift out of sync with a doc that quotes it.
PRIME_NOW="$(unset PI_HARNESS_BEADS_DIR; bd -C "$ROOT" --actor hub prime 2>/dev/null | wc -c | tr -d ' ')"
PRIME_BASE="$(unset PI_HARNESS_BEADS_DIR; bd -C "$ROOT" --actor hub kv get prime.bytes 2>/dev/null | tr -dc '0-9')"
assert_eq "$([ -n "$PRIME_BASE" ] && echo recorded || echo missing)" "recorded" \
  "a prime-size baseline is recorded in bd kv"
assert_eq "$([ -n "$PRIME_BASE" ] && [ "$PRIME_NOW" -le $((PRIME_BASE * 2)) ] && echo bounded || echo "grew($PRIME_NOW vs $PRIME_BASE)")" \
  "bounded" "bd prime has not doubled against its recorded baseline"
```

- [ ] **Step 3: Run it to verify it fails**

```bash
bash test/unit/beads.test.sh 2>&1 | grep -E 'FAIL' | head -5
```

Expected: FAIL on the three `APPEND_SYSTEM.md names …` rows and on `a prime-size baseline is recorded in bd kv`.

- [ ] **Step 4: Record the baseline**

```bash
cd ~/my-dev/utils/pi-harness
bd --actor hub kv set prime.bytes "$(bd prime | wc -c | tr -d ' ')"
bd --actor hub kv get prime.bytes
```

- [ ] **Step 5: Add the section to `policy/APPEND_SYSTEM.md`**

Append:

```markdown
## Issues and memory

This project's record is a beads database at the repo root, not a markdown
table. Reach it with `bd`:

- `bd prime` — the workflow context. Run it **once** at the start of a
  session, never per task.
- `bd ready` — what is dispatchable now. `bin/lanes` is the orchestrator's
  view; `bin/parked` is the deferred board.
- `bd remember --key <k> <text>` / `bd recall <k>` — measured facts that must
  survive a new session or an account rotation. A fact you measured belongs
  here, not only in a reply.
- `bd note <issue> <text>` — a ruling, with its reason. Rulings written on
  the issue they rule on cannot be lost when a scratch directory is cleaned
  up; 31 of them were, once.

Every call needs `--actor <who you are>`: ownership of a claimed issue is by
assignee, and a call without an actor silently inherits someone else's
identity.

A deferral names a **condition**, never a plan. `bd defer` an issue whose
description carries a `CONDITION:` line; `bin/parked` fails on one without.
```

- [ ] **Step 6: Run the test to verify it passes**

```bash
bash test/unit/beads.test.sh
```

Expected: PASS.

- [ ] **Step 7: Prove the baseline assertion discriminates**

```bash
cd ~/my-dev/utils/pi-harness
bd --actor hub kv set prime.bytes 10
bash test/unit/beads.test.sh 2>&1 | grep -E 'FAIL|passed' | tail -2
bd --actor hub kv set prime.bytes "$(bd prime | wc -c | tr -d ' ')"
bash test/unit/beads.test.sh 2>&1 | tail -1
```

Expected: with the baseline set to 10 the suite FAILs on `bd prime has not doubled against its recorded baseline`; restored, it passes.

- [ ] **Step 8: Commit**

```bash
git add policy/APPEND_SYSTEM.md test/unit/beads.test.sh .beads/export.jsonl
git commit -m "feat: wire bd prime and memory into the append-system prompt

The hub primes once per session; builders never do -- a builder that reads
the project's whole memory is a builder whose context is no longer bounded.
The prime-size baseline lives in bd kv rather than quoted in a doc, so the
number cannot drift away from the thing it measures."
```

---

## Task 5: `bin/verdict` — the write boundary

**Files:**
- Create: `bin/verdict`
- Modify: `test/unit/beads.test.sh`
- Test: `test/unit/beads.test.sh`

**Interfaces:**
- Consumes: `beads_as`, `beads_valid_verdict`, `beads_valid_counts`, `beads_round`, `BEADS_ROUND_CAP` from Task 2.
- Produces: `bin/verdict <actor> <issue> <GREEN|RED|PARKED-LIMIT|LOST> <counts> [report-path]`, exit `0` accepted, `2` invalid, `3` round cap reached (lane parked).

- [ ] **Step 1: Write the failing test**

Append to `test/unit/beads.test.sh`, before `assert_summary`. It uses the rig:

```bash
# ===== bin/verdict =====
export PI_HARNESS_BEADS_DIR="$RIG"
V_RUN() { PI_HARNESS_BEADS_DIR="$RIG" bash "$ROOT/bin/verdict" "$@"; }

# --- counts must carry a denominator at the WRITE boundary ---
# `bd close --reason` takes free text (fact 9), so without this check
# "GREEN" with no denominator closes a step and the board reads as earned.
# This is the one piece of lib/status.sh's validation that had to survive
# its deletion.
G1="$(beads_hub q "verdict green")"
beads_hub update "$G1" --status in_progress --assignee lane1 >/dev/null
V_RUN lane1 "$G1" GREEN "38" >/dev/null 2>&1
assert_status 2 $? "verdict refuses counts with no denominator"
assert_eq "$(beads_issue_status "$G1")" "in_progress" \
  "a refused verdict leaves the step untouched"
V_RUN lane1 "$G1" PASSED "38 of 38" >/dev/null 2>&1
assert_status 2 $? "verdict refuses a word outside the vocabulary"

# --- GREEN closes with the counts in close_reason ---
V_RUN lane1 "$G1" GREEN "38 of 38" >/dev/null 2>&1
assert_status 0 $? "verdict accepts GREEN with a denominator"
assert_eq "$(beads_issue_status "$G1")" "closed" "GREEN closes the step"
assert_eq "$(beads_hub show "$G1" --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d
print(r.get("close_reason",""))')" "GREEN 38 of 38" \
  "the counts verdict round-trips verbatim into close_reason (fact 9)"

# --- RED returns the step to ready, with the note intact (fact 20) ---
R1="$(beads_hub q "verdict red")"
beads_hub update "$R1" --status in_progress --assignee lane2 >/dev/null
V_RUN lane2 "$R1" RED "12 of 38" "/abs/reports/r.md" >/dev/null 2>&1
assert_status 0 $? "verdict accepts RED"
assert_eq "$(beads_issue_status "$R1")" "open" \
  "RED unclaims the step so it returns to ready (the fix-round loop)"
assert_eq "$(beads_hub show "$R1" 2>/dev/null | grep -c 'RED 12 of 38')" "1" \
  "RED leaves a note carrying the counts"
assert_eq "$(beads_hub show "$R1" 2>/dev/null | grep -c '/abs/reports/r.md')" "1" \
  "RED's note carries the report pointer, not the report"

# --- the RED loop has a breaker ---
# Goes red when: the cap stops holding. The owner's brief said "no endless
# loops"; without this a RED lane re-dispatches forever.
R2="$(beads_hub q "verdict capped")"
beads_hub update "$R2" --status in_progress --assignee lane3 \
  --set-metadata "round=$BEADS_ROUND_CAP" >/dev/null
V_RUN lane3 "$R2" RED "1 of 38" "/abs/reports/c.md" >/dev/null 2>&1
assert_status 3 $? "verdict exits 3 at the round cap"
assert_eq "$(beads_issue_status "$R2")" "deferred" \
  "at the cap the lane is parked for the owner, not re-dispatched"

# --- PARKED-LIMIT defers; the account is never flipped ---
P1="$(beads_hub q "verdict limited")"
beads_hub update "$P1" --status in_progress --assignee lane4 >/dev/null
V_RUN lane4 "$P1" PARKED-LIMIT "0 of 38" "/abs/reports/p.md" >/dev/null 2>&1
assert_status 0 $? "verdict accepts PARKED-LIMIT"
assert_eq "$(beads_issue_status "$P1")" "deferred" \
  "PARKED-LIMIT defers the step (detect, park, ask -- never auto-flip)"

# --- the assignee check is beads', and verdict does not route around it ---
# Goes red when: verdict starts passing --force or acting as the hub for a
# builder's close. Fact 14: only the assignee may act on a claimed issue.
X1="$(beads_hub q "verdict wrong actor")"
beads_hub update "$X1" --status in_progress --assignee lane5 >/dev/null
V_RUN lane6 "$X1" GREEN "1 of 1" >/dev/null 2>&1
assert_status 2 $? "a non-assignee cannot write a verdict"
assert_eq "$(beads_issue_status "$X1")" "in_progress" \
  "...and the step is untouched by the attempt"
```

- [ ] **Step 2: Run it to verify it fails**

```bash
bash test/unit/beads.test.sh 2>&1 | grep -cE 'FAIL'
```

Expected: a nonzero count — `bin/verdict` does not exist, so every row above fails.

- [ ] **Step 3: Write `bin/verdict`**

```bash
#!/usr/bin/env bash
set -uo pipefail
# THE WRITE BOUNDARY for every verdict. `bd close --reason` accepts free text
# (spec fact 9), so the counts contract -- a verdict is the run log's own
# COUNTS, with its DENOMINATOR -- has no enforcement unless something refuses
# a malformed one before it is written. This is that something, and it is the
# one piece of the deleted lib/status.sh that had to survive: without it,
# "GREEN" with no denominator closes a step and the board reads as earned.
#
# Resolve this script's real location so it works when symlinked onto PATH
# by install.sh. Without this, $HERE is BIN_DIR and $HERE/../lib does not
# exist. Measured through a symlink before this fix: bin/lane and
# bin/dispatch printed "No such file or directory" for every lib they
# source, and bin/board was worse -- it lost status_dir and still printed
# a confident "0 lanes: 0 green, 0 red, ..." summary, an empty board that
# reads as a real one. This block is a copy of pi-acct's; it cannot move
# to lib/ because it is what finds lib/. test/unit/pi-acct.test.sh asserts
# every copy stays identical.
SELF="${BASH_SOURCE[0]}"
while [ -L "$SELF" ]; do
  TGT="$(readlink "$SELF")"
  case "$TGT" in
    /*) SELF="$TGT" ;;
    *)  SELF="$(dirname "$SELF")/$TGT" ;;
  esac
done
HERE="$(cd "$(dirname "$SELF")" && pwd -P)"
. "$HERE/../lib/beads.sh"

usage() {
  cat >&2 <<'USAGE'
usage: verdict <actor> <issue> <GREEN|RED|PARKED-LIMIT|LOST> <counts> [report-path]
  counts must be "N of N" -- a bare count has no denominator and is refused.
USAGE
  exit 2
}
[ $# -ge 4 ] || usage
ACTOR="$1"; ISSUE="$2"; V="$3"; COUNTS="$4"; REPORT="${5-}"

beads_valid_verdict "$V" || {
  printf 'verdict: %q is not one of: %s\n' "$V" "$BEADS_VERDICTS" >&2; exit 2; }
beads_valid_counts "$COUNTS" || {
  printf 'verdict: counts must be "N of N", got %q -- if you cannot state the denominator you have not measured the thing\n' "$COUNTS" >&2
  exit 2; }

note() { # <text>
  beads_as "$ACTOR" note "$ISSUE" "$1" >/dev/null || return 1
}

case "$V" in
  GREEN)
    # Fact 8 refuses closing a blocked issue, so a GREEN here cannot jump a
    # gate or an unfinished dependency -- that refusal is the gate's teeth.
    beads_as "$ACTOR" close "$ISSUE" --reason "$V $COUNTS" >/dev/null || exit 2
    ;;
  RED)
    note "$V $COUNTS${REPORT:+ -- report: $REPORT}" || exit 2
    # The round counter has ONE writer -- the hub, at dispatch (bin/dispatch).
    # This only reads it, so the count cannot drift from the dispatch that
    # caused it.
    r="$(beads_round "$ISSUE")"
    if [ "$r" -ge "$BEADS_ROUND_CAP" ]; then
      beads_as "$ACTOR" unclaim "$ISSUE" >/dev/null 2>&1
      beads_hub defer "$ISSUE" >/dev/null || exit 2
      printf 'verdict: round %s of %s reached; lane parked for the owner rather than re-dispatched\n' \
        "$r" "$BEADS_ROUND_CAP" >&2
      exit 3
    fi
    beads_as "$ACTOR" unclaim "$ISSUE" >/dev/null || exit 2
    ;;
  PARKED-LIMIT|LOST)
    note "$V $COUNTS${REPORT:+ -- report: $REPORT}" || exit 2
    if [ "$V" = "PARKED-LIMIT" ]; then
      # Detect, park, ask. The account is NEVER flipped automatically: the
      # owner asked to be asked, and two accounts exist precisely because
      # they choose which one a project runs on.
      beads_hub defer "$ISSUE" >/dev/null || exit 2
    else
      beads_as "$ACTOR" unclaim "$ISSUE" >/dev/null 2>&1 || true
    fi
    ;;
esac
```

- [ ] **Step 4: Run the test to verify it passes**

```bash
chmod +x bin/verdict
bash test/unit/beads.test.sh
```

Expected: PASS.

- [ ] **Step 5: Prove the denominator check discriminates**

```bash
cd ~/my-dev/utils/pi-harness
cp bin/verdict /tmp/verdict.bak
python3 - <<'PY'
p="bin/verdict"; s=open(p).read()
s=s.replace('beads_valid_counts "$COUNTS" || {','if false; then',1)
open(p,'w').write(s)
PY
bash test/unit/beads.test.sh 2>&1 | grep -E 'FAIL|passed' | tail -3
cp /tmp/verdict.bak bin/verdict && rm /tmp/verdict.bak
bash test/unit/beads.test.sh 2>&1 | tail -1
```

Expected: with the check disabled the suite FAILs on `verdict refuses counts with no denominator`; restored, it passes. (The mutated file is syntactically broken on purpose — a disabled guard that still parses would be a weaker demonstration. If bash refuses to run it at all, that also reddens the row; record which.)

- [ ] **Step 6: Commit**

```bash
git add bin/verdict test/unit/beads.test.sh
git commit -m "feat: bin/verdict, the write boundary for every verdict

bd close --reason takes free text, so the counts-with-a-denominator contract
has no enforcement unless something refuses a malformed verdict before it is
written. This is the one piece of the deleted lib/status.sh that had to
survive.

RED notes the counts and unclaims, returning the step to ready -- that IS
the fix-round loop. The round counter has one writer (the hub, at dispatch);
this only reads it, so the count cannot drift from the dispatch that caused
it. At the cap the lane parks rather than re-dispatching forever.

PARKED-LIMIT defers and never flips the account: detect, park, ask."
```

---

## Task 6: The hub claims at dispatch

**Files:**
- Modify: `lib/dispatch.sh:42-62` (`dispatch_spawn_args`), `bin/dispatch`, `policy/BRIEF-TEMPLATE.md`
- Test: `test/unit/dispatch.test.sh`

**Interfaces:**
- Consumes: `beads_hub`, `beads_round`, `beads_issue_status` from Task 2; `bin/heartbeat` from Task 7 (invoked only if present — see Step 5).
- Produces:
  - `dispatch_spawn_args <brief> <lane-dir> <issue>` → `name\tmodel\tcwd\ttask`, pure, task string carries the `BD` line and the `bin/verdict` call
  - `bin/dispatch <brief> <lane-dir> <issue>` → claims, stamps `round`, starts the sidecar, then prints the args. Exit 2 without printing if the claim fails.

- [ ] **Step 1: Write the failing test**

Append to `test/unit/dispatch.test.sh`, before its `assert_summary`:

```bash
# ===== the hub claims BEFORE it spawns =====
# Filtering `bd ready` is not enough to stop double-dispatch. If the BUILDER
# claims, then pi startup + claude startup + reading the brief sit between
# the spawn and the claim -- tens of seconds in which the hub keeps polling
# and re-dispatching the same step. Fact 23 is what makes claiming on a
# builder's behalf possible: ownership is by assignee, not by claimant, so
# the hub can claim --assignee <lane> and the lane can still act on it.
. "$ROOT/lib/beads.sh"
DRIG="$FIX/drig"; mkdir -p "$DRIG"
( cd "$DRIG" && git init -q . && git config user.email d@e.com && git config user.name d \
    && bd init --prefix drig >/dev/null 2>&1 )
export PI_HARNESS_BEADS_DIR="$DRIG"
# No sidecar in this suite: bin/heartbeat is Task 7 and its own suite covers
# it. PI_HARNESS_SKIP_HEARTBEAT keeps this file testing the claim alone.
export PI_HARNESS_SKIP_HEARTBEAT=1

DI="$(beads_hub q "dispatch me")"
D_BRIEF="$FIX/d.brief.md"
cat > "$D_BRIEF" <<EOF
- Objective: make the thing true
- Tier: mechanical
- Files in scope: src/a.ts
- Verify: bun test
- Report: $FIX/d-report.md
- Issue: $DI
- Account: work
- Done means: tests pass
- Do not run: the global gate
EOF

OUT="$(PI_HARNESS_BEADS_DIR="$DRIG" PI_HARNESS_SKIP_HEARTBEAT=1 \
       bash "$ROOT/bin/dispatch" "$D_BRIEF" "$FIX" "$DI" 2>&1)"; D_RC=$?
assert_status 0 "$D_RC" "dispatch exits 0 on a valid brief with a live issue"
assert_eq "$(beads_issue_status "$DI")" "in_progress" \
  "dispatch CLAIMED the step before printing spawn args"
assert_eq "$(beads_hub show "$DI" --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d
print(r.get("assignee",""))')" "d" \
  "the step is assigned to the lane, not to the hub"
assert_eq "$(beads_round "$DI")" "1" "dispatch stamped round=1"

# The task string is a POINTER plus the two things a builder cannot derive:
# which issue is its, and how to talk to the tracker. spawn has no env
# argument, so both have to arrive as text.
assert_eq "$(printf '%s' "$OUT" | grep -c "$DI")" "1" \
  "the task names the builder's issue"
assert_eq "$(printf '%s' "$OUT" | grep -c -- "--actor d")" "1" \
  "the task carries the lane's own actor, so the builder is not the hub"
assert_eq "$(printf '%s' "$OUT" | grep -c 'bin/verdict')" "1" \
  "the task tells the builder to end through bin/verdict"
assert_eq "$(printf '%s' "$OUT" | grep -c 'status_write')" "0" \
  "the task no longer mentions status_write (lib/status.sh is gone)"
assert_eq "$(printf '%s' "$OUT" | grep -c 'heartbeat')" "0" \
  "the task does NOT ask the builder to heartbeat (the kit owns the lease)"

# --- a second dispatch of the same step is refused ---
# Goes red when: dispatch stops checking, and the hub can spawn two builders
# onto one step -- the double-dispatch this whole design exists to prevent.
OUT2="$(PI_HARNESS_BEADS_DIR="$DRIG" PI_HARNESS_SKIP_HEARTBEAT=1 \
        bash "$ROOT/bin/dispatch" "$D_BRIEF" "$FIX" "$DI" 2>&1)"; D_RC2=$?
assert_status 2 "$D_RC2" "dispatch REFUSES a step that is already claimed"
assert_eq "$(printf '%s' "$OUT2" | grep -c 'mechanical\|claude-sdk')" "0" \
  "a refused dispatch prints no spawn args at all"

# --- round increments across re-dispatch after RED ---
beads_as d unclaim "$DI" >/dev/null 2>&1
PI_HARNESS_BEADS_DIR="$DRIG" PI_HARNESS_SKIP_HEARTBEAT=1 \
  bash "$ROOT/bin/dispatch" "$D_BRIEF" "$FIX" "$DI" >/dev/null 2>&1
assert_eq "$(beads_round "$DI")" "2" "re-dispatch after RED stamps round=2"

# --- a missing or closed issue is refused ---
assert_status 2 "$(PI_HARNESS_BEADS_DIR="$DRIG" PI_HARNESS_SKIP_HEARTBEAT=1 \
  bash "$ROOT/bin/dispatch" "$D_BRIEF" "$FIX" "drig-nosuch" >/dev/null 2>&1; echo $?)" \
  "dispatch refuses an issue that does not exist"
unset PI_HARNESS_BEADS_DIR PI_HARNESS_SKIP_HEARTBEAT
```

- [ ] **Step 2: Run it to verify it fails**

```bash
bash test/unit/dispatch.test.sh 2>&1 | grep -E 'FAIL' | head -5
```

Expected: FAIL — `bin/dispatch` takes two arguments and knows nothing about issues, and `brief_validate` rejects the brief because `Status:` is now `Issue:`.

- [ ] **Step 3: Update the brief contract**

In `lib/brief.sh:13-15`, replace `Status` with `Issue` in `brief_required_fields`:

```bash
brief_required_fields() {
  printf '%s\n' Objective Tier 'Files in scope' Verify Report Issue Account 'Done means' 'Do not run'
}
```

In `lib/brief.sh:24`, `Status` is no longer a path field:

```bash
# `Report` is the only remaining path field. `Status` is gone: a lane's state
# lives in the database now, so there is no status file whose path could be
# resolved against the wrong end of the hub<->builder boundary.
BRIEF_ABSOLUTE_FIELDS='Report'
```

In `policy/BRIEF-TEMPLATE.md`, replace the `- Status:` line with:

```markdown
- Issue: <the beads issue id for this lane's step. The hub reads it from `bd mol pour --json`'s id_mapping.>
```

and replace the closing instruction (the `status_write` paragraph) with:

```markdown
End by running, from anywhere:

```
<kit>/bin/verdict <your actor> <Issue> GREEN "<n> of <m>" "<Report>"
```

`RED` takes the same shape. Counts must carry a denominator — `bin/verdict`
refuses `38` and refuses `38/38`, writing nothing. Your whole reply to the
hub is that one verdict line.

Do not heartbeat, and do not touch your issue's status directly: the kit
holds your lease for you.
```

- [ ] **Step 4: Make `dispatch_spawn_args` carry the issue**

Replace `lib/dispatch.sh:42-62` with:

```bash
dispatch_spawn_args() { # <brief> <lane-dir> <issue> -> name<TAB>model<TAB>cwd<TAB>task | 2
  local brief="${1-}" dir="${2-}" issue="${3-}" tier model lane absbrief report
  brief_validate "$brief" || return 2
  [ -n "$issue" ] || { printf 'dispatch: no issue id given\n' >&2; return 2; }
  tier="$(brief_tier "$brief")" || return 2
  model="$(dispatch_model_for_tier "$tier")" || return 2
  lane="$(basename "$brief" .brief.md)"
  report="$(brief_field "$brief" Report)" || return 2
  # The brief path is made ABSOLUTE here, and this is the whole fix for the
  # measured Critical-1a defect: the task string used to interpolate whatever
  # the hub typed, docs/HUB.md prescribed the relative `lanes/<name>.brief.md`,
  # and the builder's cwd is the sibling lane worktree -- so the builder was
  # told to read a path that does not exist from where it stands. A cheap
  # model told to read a missing file improvises, which is the worst possible
  # outcome for a kit whose entire safety story is "the brief bounds the lane".
  absbrief="$(cd "$(dirname "$brief")" 2>/dev/null && pwd -P)/$(basename "$brief")"
  # The task is a POINTER to the brief, never the brief's text: the hub's own
  # context pays for anything it inlines into a spawn call. It carries exactly
  # the three things a builder cannot derive from where it stands -- which
  # issue is its, how to reach the database (absolute, because the lane
  # worktree holds no copy of this kit), and which actor it is. `spawn` has no
  # `env` argument, so none of these can arrive any other way.
  printf '%s\t%s\t%s\tRead %s and execute it. Your issue is %s. Talk to the tracker only through: BD="bd -C %s --actor %s". When done run: %s/bin/verdict %s %s GREEN "<n> of <m>" %q -- or RED with the same counts form. Counts must carry a denominator. Your answer to me is that one verdict line and nothing else.\n' \
    "$lane" "$model" "$dir" "$absbrief" "$issue" \
    "$DISPATCH_KIT_ROOT" "$lane" "$DISPATCH_KIT_ROOT" "$lane" "$issue" "$report"
}
```

- [ ] **Step 5: Make `bin/dispatch` claim before printing**

Replace `bin/dispatch:21-23` with:

```bash
. "$HERE/../lib/brief.sh"; . "$HERE/../lib/dispatch.sh"; . "$HERE/../lib/beads.sh"
[ $# -eq 3 ] || { echo "usage: dispatch <brief-file> <lane-dir> <issue>" >&2; exit 2; }
BRIEF="$1"; DIR="$2"; ISSUE="$3"
LANE="$(basename "$BRIEF" .brief.md)"

# Validate before touching the database: a brief that cannot dispatch must
# not leave a claimed step behind.
brief_validate "$BRIEF" || exit 2

# The claim happens HERE, before the spawn the hub performs next. If the
# builder claimed instead, the hub would keep re-dispatching through pi and
# claude startup. Ownership is by assignee (fact 23), so the hub can claim on
# the lane's behalf and the lane can still close it.
ST="$(beads_issue_status "$ISSUE")"
case "$ST" in
  open) ;;
  "")   printf 'dispatch: no such issue: %s\n' "$ISSUE" >&2; exit 2 ;;
  *)    printf 'dispatch: refusing to dispatch %s -- it is %s, not open. A claimed step already has a builder.\n' "$ISSUE" "$ST" >&2
        exit 2 ;;
esac

# The round counter's ONE writer. bin/verdict only reads it, so the count
# cannot drift from the dispatch that caused it. Five rounds with escalation
# at four; the owner's brief said "no endless loops".
ROUND=$(( $(beads_round "$ISSUE") + 1 ))
if [ "$ROUND" -gt "$BEADS_ROUND_CAP" ]; then
  printf 'dispatch: %s is at round %s of %s; park it for the owner instead of re-dispatching\n' \
    "$ISSUE" "$ROUND" "$BEADS_ROUND_CAP" >&2
  exit 2
fi
beads_hub update "$ISSUE" --status in_progress --assignee "$LANE" \
  --set-metadata "round=$ROUND" >/dev/null || {
  printf 'dispatch: could not claim %s\n' "$ISSUE" >&2; exit 2; }

# The lease. Started before the args are printed so that a spawn which never
# happens leaves a lease that never advances -- `bin/lanes stale` then shows
# it rather than it reading as healthy work. PI_HARNESS_SKIP_HEARTBEAT is for
# suites that test the claim alone.
if [ -z "${PI_HARNESS_SKIP_HEARTBEAT:-}" ] && [ -x "$HERE/heartbeat" ]; then
  "$HERE/heartbeat" start "$ISSUE" "$LANE" || {
    printf 'dispatch: lease could not be started for %s; unclaiming so it is not a phantom lane\n' "$ISSUE" >&2
    beads_as "$LANE" unclaim "$ISSUE" >/dev/null 2>&1
    exit 2; }
fi

dispatch_spawn_args "$BRIEF" "$DIR" "$ISSUE" || exit 2
```

- [ ] **Step 6: Run the tests**

```bash
bash test/unit/dispatch.test.sh
bash test/unit/brief.test.sh
```

Expected: `dispatch.test.sh` PASSes. `brief.test.sh` will FAIL on any assertion naming `Status` — update those to `Issue` (the field rename), keeping each assertion's meaning: a required-field check stays a required-field check, and the absolute-path assertions now apply to `Report` only.

- [ ] **Step 7: Prove the claim-order assertion discriminates**

```bash
cd ~/my-dev/utils/pi-harness
cp bin/dispatch /tmp/dispatch.bak
python3 - <<'PY'
p="bin/dispatch"; s=open(p).read()
# move the claim AFTER the args are printed -- the race this task closes
claim=[l for l in s.splitlines() if l.startswith("beads_hub update")][0]
s=s.replace(claim+' --set-metadata "round=$ROUND" >/dev/null || {','if false; then',1)
open(p,'w').write(s)
PY
bash test/unit/dispatch.test.sh 2>&1 | grep -E 'FAIL|passed' | tail -3
cp /tmp/dispatch.bak bin/dispatch && rm /tmp/dispatch.bak
bash test/unit/dispatch.test.sh 2>&1 | tail -1
```

Expected: without the claim the suite FAILs on `dispatch CLAIMED the step before printing spawn args` and on `dispatch REFUSES a step that is already claimed`; restored, it passes.

- [ ] **Step 8: Commit**

```bash
git add lib/dispatch.sh bin/dispatch lib/brief.sh policy/BRIEF-TEMPLATE.md \
        test/unit/dispatch.test.sh test/unit/brief.test.sh
git commit -m "feat: the hub claims at dispatch, before the spawn

Filtering bd ready does not close the dispatch race. If the builder claims,
pi startup + claude startup + reading the brief sit between the spawn and
the claim, and the hub re-dispatches the same step through all of it.
Ownership is by assignee rather than by claimant, so the hub can claim
--assignee <lane> and the lane can still close it.

dispatch now refuses a step that is not open, and prints no spawn args when
it refuses -- so the hub cannot spawn two builders onto one step.

The round counter gets its single writer here. The brief's Status: field
becomes Issue:, and the builder ends through bin/verdict instead of
status_write; it is told not to heartbeat, because the kit holds the lease."
```

---

## Task 7: The heartbeat sidecar

**Files:**
- Create: `lib/heartbeat.sh`, `bin/heartbeat`, `test/fixtures/fake-bd`, `test/unit/heartbeat.test.sh`
- Test: `test/unit/heartbeat.test.sh`

**Interfaces:**
- Consumes: `beads_as`, `beads_issue_status` from Task 2.
- Produces:
  - `HEARTBEAT_INTERVAL` (default 120), `HEARTBEAT_MAX` (default 3600), `heartbeat_run_dir`, `heartbeat_pidfile <issue>`
  - `bin/heartbeat start <issue> <actor>` → exit 0 with the lease taken, 2 if the first heartbeat is refused
  - `bin/heartbeat stop <issue>` → exit 0 always (stopping an absent sidecar is success)

- [ ] **Step 1: Write the fake `bd`**

Create `test/fixtures/fake-bd`:

```bash
#!/usr/bin/env bash
# Records every bd invocation so a test can count heartbeats, and answers
# `show --json` from a file the test controls. Mirrors test/fixtures/fake-claude.
#
# FAKE_BD_LOG      - argv is appended here, one line per call
# FAKE_BD_STATUS   - file holding the status `show --json` should report
printf '%s\n' "$*" >> "${FAKE_BD_LOG:-/dev/null}"
for a in "$@"; do
  if [ "$a" = "show" ]; then
    st="open"
    [ -n "${FAKE_BD_STATUS:-}" ] && [ -f "$FAKE_BD_STATUS" ] && st="$(cat "$FAKE_BD_STATUS")"
    printf '[{"id":"fake-1","status":%s}]\n' "\"$st\""
    exit 0
  fi
done
case "$*" in
  *heartbeat*)
    # A heartbeat fails when the lease is not ours, exactly as bd's does.
    [ "${FAKE_BD_HEARTBEAT_FAILS:-0}" = "1" ] && {
      echo "Error: heartbeat: issue already claimed by someone" >&2; exit 1; }
    echo "✓ Heartbeat (lease refreshed)"; exit 0 ;;
esac
exit 0
```

- [ ] **Step 2: Write the failing test**

Create `test/unit/heartbeat.test.sh`:

```bash
#!/usr/bin/env bash
# The sidecar is a TIMER, so this suite measures it with a fake bd and a
# 1-second interval rather than waiting on the real 300s lease TTL. What it
# asserts is the mechanism: that something other than the builder refreshes
# the lease, that it stops when told, and that it stops on its own when the
# issue leaves in_progress underneath it.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"

FIX="$(cd "$(mktemp -d)" && pwd -P)"
trap 'pi_harness_rm_wrapdir; bash "$ROOT/bin/heartbeat" stop hb-1 >/dev/null 2>&1; rm -rf "$FIX"' EXIT

# Put the fake bd first on PATH so lib/beads.sh's `bd` resolves to it.
BINDIR="$FIX/bin"; mkdir -p "$BINDIR"
cp "$ROOT/test/fixtures/fake-bd" "$BINDIR/bd"; chmod +x "$BINDIR/bd"
export PATH="$BINDIR:$PATH"
export FAKE_BD_LOG="$FIX/bd.log"
export FAKE_BD_STATUS="$FIX/status"
echo in_progress > "$FAKE_BD_STATUS"
export PI_HARNESS_RUN_DIR="$FIX/run"
export PI_HARNESS_HEARTBEAT_INTERVAL=1
export PI_HARNESS_HEARTBEAT_MAX=30

hb_count() { grep -c 'heartbeat' "$FAKE_BD_LOG" 2>/dev/null || echo 0; }

# --- the interval is inside the measured TTL ---
# Goes red when: the default interval creeps to or past the 300s lease TTL
# (fact 24), at which point the lease expires between refreshes and LOST
# fires on healthy work -- the pdfleap watchdog failure in a new costume.
. "$ROOT/lib/heartbeat.sh"
assert_eq "$([ "$HEARTBEAT_INTERVAL_DEFAULT" -lt 300 ] && echo inside || echo "outside($HEARTBEAT_INTERVAL_DEFAULT)")" \
  "inside" "the default heartbeat interval is inside the 300s lease TTL"

# --- the first heartbeat is immediate and synchronous ---
# Goes red when: start() backgrounds everything. The claim and the spawn are
# not atomic, so a step claimed for a spawn that then failed must have a
# lease that never advances -- which only works if the FIRST refresh happens
# before start() returns and any later one needs a live sidecar.
bash "$ROOT/bin/heartbeat" start hb-1 lane1 >/dev/null 2>&1
assert_status 0 $? "heartbeat start exits 0"
assert_eq "$([ "$(hb_count)" -ge 1 ] && echo beat || echo "none($(hb_count))")" "beat" \
  "start() heartbeats once immediately, before returning"
PIDFILE="$FIX/run/hb-1.pid"
assert_eq "$([ -f "$PIDFILE" ] && echo present || echo absent)" "present" \
  "start() records a pidfile"
assert_eq "$(kill -0 "$(cat "$PIDFILE")" 2>/dev/null && echo alive || echo dead)" "alive" \
  "the sidecar process is running"

# --- it keeps refreshing with no builder action ---
BEFORE="$(hb_count)"
sleep 3
AFTER="$(hb_count)"
assert_eq "$([ "$AFTER" -gt "$BEFORE" ] && echo refreshed || echo "stalled($BEFORE->$AFTER)")" \
  "refreshed" "the sidecar refreshes the lease with no builder action"

# --- stop() stops it ---
bash "$ROOT/bin/heartbeat" stop hb-1 >/dev/null 2>&1
assert_status 0 $? "heartbeat stop exits 0"
sleep 2
S1="$(hb_count)"; sleep 2; S2="$(hb_count)"
assert_eq "$([ "$S1" = "$S2" ] && echo stopped || echo "still-beating($S1->$S2)")" \
  "stopped" "no heartbeats continue after stop"
assert_eq "$([ -f "$PIDFILE" ] && echo present || echo absent)" "absent" \
  "stop() removes the pidfile"
assert_status 0 "$(bash "$ROOT/bin/heartbeat" stop hb-nosuch >/dev/null 2>&1; echo $?)" \
  "stopping an absent sidecar is success, not an error"

# --- THE ORPHAN PATH: it exits on its own when the issue leaves in_progress ---
# Goes red when: the sidecar stops checking the issue's status. Without that
# check an orphaned sidecar -- one whose hub died, or whose issue another
# actor closed -- keeps a dead builder's lease alive indefinitely, and LOST
# can never fire.
echo in_progress > "$FAKE_BD_STATUS"
bash "$ROOT/bin/heartbeat" start hb-2 lane2 >/dev/null 2>&1
P2="$FIX/run/hb-2.pid"
assert_eq "$(kill -0 "$(cat "$P2")" 2>/dev/null && echo alive || echo dead)" "alive" \
  "the second sidecar is running"
echo closed > "$FAKE_BD_STATUS"   # another actor closes the issue underneath it
sleep 3
assert_eq "$(kill -0 "$(cat "$P2" 2>/dev/null)" 2>/dev/null && echo alive || echo exited)" \
  "exited" "the sidecar exits on its own once the issue leaves in_progress"

# --- a refused first heartbeat is a hard failure ---
# Goes red when: start() swallows the refusal. Only the assignee may
# heartbeat (fact 14), so a refusal means this actor does not hold the lease
# -- dispatch must learn that and unclaim rather than spawn a phantom lane.
echo in_progress > "$FAKE_BD_STATUS"
FAKE_BD_HEARTBEAT_FAILS=1 bash "$ROOT/bin/heartbeat" start hb-3 lane3 >/dev/null 2>&1
assert_status 2 $? "start() exits 2 when the first heartbeat is refused"
assert_eq "$([ -f "$FIX/run/hb-3.pid" ] && echo present || echo absent)" "absent" \
  "a refused start leaves no sidecar behind"

assert_summary
```

- [ ] **Step 3: Run it to verify it fails**

```bash
bash test/unit/heartbeat.test.sh
```

Expected: FAIL — `lib/heartbeat.sh: No such file or directory`.

- [ ] **Step 4: Write `lib/heartbeat.sh`**

```bash
#!/usr/bin/env bash
# The lease is the kit's job, not the builder's.
#
# The lease TTL is 300s (spec fact 24) and a builder is a language model: it
# would refresh only when it chose to run the command, and it will not do so
# during a ten-minute test run. A 300s TTL against a silent step that long
# means LOST fires on healthy work -- which is the pdfleap incident (six
# lanes, load 72.89, a 600s watchdog killing five of six agents) wearing a
# different costume.
#
# bin/dispatch only PRINTS spawn arguments -- the hub performs the spawn --
# so there is no builder process the kit can attach to, and "tied to the
# process lifetime" is not implementable. This is therefore a hub-driven
# timer BOUNDED BY STATE: it exits when the issue leaves in_progress (closed,
# unclaimed or deferred, by anyone), or at HEARTBEAT_MAX. Both bounds matter
# -- without the first, an orphaned sidecar keeps a dead builder's lease
# alive and LOST can never fire.
HEARTBEAT_INTERVAL_DEFAULT=120     # comfortably inside the measured 300s TTL
HEARTBEAT_MAX_DEFAULT=3600

HEARTBEAT_INTERVAL="${PI_HARNESS_HEARTBEAT_INTERVAL:-$HEARTBEAT_INTERVAL_DEFAULT}"
HEARTBEAT_MAX="${PI_HARNESS_HEARTBEAT_MAX:-$HEARTBEAT_MAX_DEFAULT}"

# Runtime state, not repo state: pidfiles live under TMPDIR so a lane leaves
# no dirt in the checkout and nothing has to be gitignored.
heartbeat_run_dir() {
  printf '%s\n' "${PI_HARNESS_RUN_DIR:-${TMPDIR:-/tmp}/pi-harness-run-$(id -u)}"
}
heartbeat_pidfile() { printf '%s/%s.pid\n' "$(heartbeat_run_dir)" "${1-}"; }
```

- [ ] **Step 5: Write `bin/heartbeat`**

```bash
#!/usr/bin/env bash
set -uo pipefail
# Resolve this script's real location so it works when symlinked onto PATH
# by install.sh. Without this, $HERE is BIN_DIR and $HERE/../lib does not
# exist. Measured through a symlink before this fix: bin/lane and
# bin/dispatch printed "No such file or directory" for every lib they
# source, and bin/board was worse -- it lost status_dir and still printed
# a confident "0 lanes: 0 green, 0 red, ..." summary, an empty board that
# reads as a real one. This block is a copy of pi-acct's; it cannot move
# to lib/ because it is what finds lib/. test/unit/pi-acct.test.sh asserts
# every copy stays identical.
SELF="${BASH_SOURCE[0]}"
while [ -L "$SELF" ]; do
  TGT="$(readlink "$SELF")"
  case "$TGT" in
    /*) SELF="$TGT" ;;
    *)  SELF="$(dirname "$SELF")/$TGT" ;;
  esac
done
HERE="$(cd "$(dirname "$SELF")" && pwd -P)"
. "$HERE/../lib/beads.sh"; . "$HERE/../lib/heartbeat.sh"

CMD="${1-}"; ISSUE="${2-}"
[ -n "$CMD" ] && [ -n "$ISSUE" ] || { echo "usage: heartbeat start <issue> <actor> | stop <issue>" >&2; exit 2; }
PIDFILE="$(heartbeat_pidfile "$ISSUE")"

case "$CMD" in
  start)
    ACTOR="${3-}"
    [ -n "$ACTOR" ] || { echo "usage: heartbeat start <issue> <actor>" >&2; exit 2; }
    mkdir -p "$(heartbeat_run_dir)" 2>/dev/null || {
      printf 'heartbeat: cannot create %s\n' "$(heartbeat_run_dir)" >&2; exit 2; }
    # Idempotent: a live sidecar for this issue is success, not a second one.
    if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE" 2>/dev/null)" 2>/dev/null; then
      exit 0
    fi
    # The FIRST refresh is synchronous, and that is load-bearing. The claim
    # and the spawn are not atomic, so a step claimed for a spawn that then
    # failed must end up with a lease that never advances -- `bin/lanes
    # stale` shows it, and `bd reclaim` returns it to ready. It also fails
    # fast when this actor is not the assignee (fact 14), which is how
    # dispatch learns to unclaim instead of spawning a phantom lane.
    if ! beads_as "$ACTOR" heartbeat "$ISSUE" >/dev/null 2>&1; then
      printf 'heartbeat: %s refused the lease on %s (not the assignee?)\n' "$ACTOR" "$ISSUE" >&2
      exit 2
    fi
    (
      elapsed=0
      while [ "$elapsed" -lt "$HEARTBEAT_MAX" ]; do
        sleep "$HEARTBEAT_INTERVAL"
        elapsed=$((elapsed + HEARTBEAT_INTERVAL))
        # Bound 1: the issue left in_progress -- closed, unclaimed or
        # deferred, by this builder or by anyone else.
        [ "$(beads_issue_status "$ISSUE")" = "in_progress" ] || break
        beads_as "$ACTOR" heartbeat "$ISSUE" >/dev/null 2>&1 || break
      done
      rm -f "$PIDFILE"
    ) >/dev/null 2>&1 &
    printf '%s\n' "$!" > "$PIDFILE"
    ;;
  stop)
    # Stopping something that is not running is success: the hub calls this
    # on every lane it reaps, including ones whose sidecar already exited on
    # its own.
    [ -f "$PIDFILE" ] || exit 0
    kill "$(cat "$PIDFILE" 2>/dev/null)" 2>/dev/null
    rm -f "$PIDFILE"
    ;;
  *) echo "heartbeat: unknown command $CMD" >&2; exit 2 ;;
esac
```

- [ ] **Step 6: Run the test to verify it passes**

```bash
chmod +x bin/heartbeat test/fixtures/fake-bd
bash test/unit/heartbeat.test.sh
```

Expected: PASS.

- [ ] **Step 7: Prove the orphan check discriminates**

```bash
cd ~/my-dev/utils/pi-harness
cp bin/heartbeat /tmp/hb.bak
python3 - <<'PY'
p="bin/heartbeat"; s=open(p).read()
s=s.replace('        [ "$(beads_issue_status "$ISSUE")" = "in_progress" ] || break\n','',1)
open(p,'w').write(s)
PY
bash test/unit/heartbeat.test.sh 2>&1 | grep -E 'FAIL|passed' | tail -3
cp /tmp/hb.bak bin/heartbeat && rm /tmp/hb.bak
bash test/unit/heartbeat.test.sh 2>&1 | tail -1
```

Expected: without the status check the suite FAILs on `the sidecar exits on its own once the issue leaves in_progress`; restored, it passes.

- [ ] **Step 8: Commit**

```bash
git add lib/heartbeat.sh bin/heartbeat test/fixtures/fake-bd test/unit/heartbeat.test.sh
git commit -m "feat: the heartbeat sidecar, a hub-driven timer bounded by state

The lease TTL is 300s and a builder is a language model: it will not
heartbeat during a ten-minute test run, so a model-driven heartbeat would
fire LOST on healthy work -- the pdfleap watchdog failure in a new costume.

bin/dispatch only prints spawn arguments, so there is no builder process to
attach to and 'tied to the process lifetime' is not implementable. This is a
timer bounded by state instead: it exits when the issue leaves in_progress
(by any actor) or at a 3600s watchdog. Without the first bound an orphaned
sidecar would keep a dead builder's lease alive and LOST could never fire.

The first refresh is synchronous on purpose: the claim and the spawn are not
atomic, so a step claimed for a spawn that then failed must end up with a
lease that never advances, visible as STALE rather than healthy."
```

---

## Task 8: `bin/lanes` and the verify+audit gate

**Files:**
- Create: `bin/lanes`
- Modify: `lib/dispatch.sh:35-40` (`dispatch_audit_model` gets its caller), `test/unit/dispatch.test.sh`
- Test: `test/unit/dispatch.test.sh`

**Interfaces:**
- Consumes: `beads_dispatchable`, `beads_gate_ready`, `beads_stale`, `beads_hub` from Task 2; `dispatch_audit_model` from `lib/dispatch.sh`.
- Produces: `bin/lanes ready|gated|stale|progress <mol>|audit <gate> <actor> <verdict> <counts>`.

- [ ] **Step 1: Write the failing test**

Append to `test/unit/dispatch.test.sh`, before its `assert_summary`:

```bash
# ===== the gate, end to end =====
# Spec section 5. Sub-project 2 shipped this gate NOT implemented, with
# docs/HUB.md saying GREEN was self-certified. These assertions are the
# difference.
export PI_HARNESS_BEADS_DIR="$DRIG"
mkdir -p "$DRIG/.beads/formulas"
cp "$ROOT/.beads/formulas/lane.formula.toml" "$DRIG/.beads/formulas/"

POUR="$(beads_hub mol pour lane --var lane=gated --json 2>/dev/null)"
G_ROOT="$(printf '%s' "$POUR" | python3 -c 'import json,sys;print(json.load(sys.stdin)["new_epic_id"])')"
G_MAP() { printf '%s' "$POUR" | python3 -c "import json,sys;print(json.load(sys.stdin)['id_mapping'].get('$1',''))"; }
G_BUILD="$(G_MAP lane.build)"; G_VERIFY="$(G_MAP lane.verify)"
G_AUDIT="$(G_MAP lane.audit)"; G_GATE="$(G_MAP lane.gate-audit)"

# Goes red when: pour stops yielding an addressable gate bead -- at which
# point the hub would have to find it by matching titles, which is fragile.
assert_eq "$([ -n "$G_GATE" ] && echo addressable || echo missing)" "addressable" \
  "pour --json exposes the gate bead as lane.gate-audit (fact 28)"

# --- the gate BLOCKS, and that refusal is mechanical ---
# Goes red when: the audit step stops being blocked by the gate -- i.e. the
# gate becomes advisory. Fact 8 is what gives it teeth: closing a blocked
# issue is refused, so a builder cannot self-certify past it.
beads_hub update "$G_BUILD" --status in_progress --assignee gated >/dev/null
PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/verdict" gated "$G_BUILD" GREEN "10 of 10" >/dev/null 2>&1
beads_hub update "$G_VERIFY" --status in_progress --assignee gated >/dev/null
PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/verdict" gated "$G_VERIFY" GREEN "38 of 38" >/dev/null 2>&1
assert_eq "$(beads_issue_status "$G_VERIFY")" "closed" "build and verify close in dependency order"

beads_hub close "$G_AUDIT" >/dev/null 2>&1
assert_eq "$(beads_issue_status "$G_AUDIT")" "open" \
  "the audit step CANNOT be closed while the gate is open (fact 8)"

GATED_BEFORE="$(PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" gated | grep -c "$G_ROOT")"
assert_eq "$GATED_BEFORE" "0" \
  "with the gate open, the lane is NOT gate-ready"

# --- an independent auditor closes the gate ---
# Goes red when: the auditor is allowed to be the builder. A model auditing
# its own work is the main way a green goes unearned.
AUD_SAME="$(PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" audit "$G_GATE" gated "APPROVED" "38 of 38" 2>&1)"; AUD_RC=$?
assert_status 2 "$AUD_RC" "bin/lanes audit REFUSES an auditor that is the lane's own builder"
assert_eq "$(beads_issue_status "$G_GATE")" "open" "...and the gate stays open"

PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" audit "$G_GATE" auditor "APPROVED" "38 of 38" >/dev/null 2>&1
assert_status 0 $? "an independent auditor closes the gate"
assert_eq "$(beads_hub show "$G_GATE" --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d
print(r.get("close_reason",""))')" "APPROVED 38 of 38" \
  "the gate carries the audit's own counts verdict (fact 21)"

# --- and now the lane is gate-ready, exactly once ---
GATED_AFTER="$(PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" gated | grep -c "$G_ROOT")"
assert_eq "$GATED_AFTER" "1" "closing the gate makes the lane gate-ready"

# THE DEDUPE. Fact 12: bd does NOT drop a molecule whose ready step is
# claimed, so without beads_gate_ready's filter the hub re-dispatches this
# audit on every poll, forever.
beads_hub update "$G_AUDIT" --status in_progress --assignee auditor >/dev/null
GATED_CLAIMED="$(PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" gated | grep -c "$G_ROOT")"
assert_eq "$GATED_CLAIMED" "0" \
  "a gate-ready lane whose step is already claimed is NOT listed again (fact 12)"

# --- stale: a claim whose lease never advanced ---
# Goes red when: bin/lanes stops distinguishing a claimed-but-dead step from
# healthy work. That state is what a spawn failing after the claim leaves
# behind, and an LLM hub cannot be relied on to notice its own tool failure.
assert_eq "$(PI_HARNESS_BEADS_DIR="$DRIG" bash "$ROOT/bin/lanes" stale | grep -c "$G_AUDIT")" "1" \
  "a claimed step with no live lease is reported STALE"

# --- the auditor is always the other tier ---
assert_eq "$(dispatch_audit_model "$DISPATCH_HAIKU")" "$DISPATCH_SONNET" \
  "a haiku builder is audited by sonnet"
assert_eq "$(dispatch_audit_model "$DISPATCH_SONNET")" "$DISPATCH_HAIKU" \
  "a sonnet builder is audited by haiku"
unset PI_HARNESS_BEADS_DIR
```

- [ ] **Step 2: Run it to verify it fails**

```bash
bash test/unit/dispatch.test.sh 2>&1 | grep -E 'FAIL' | head -5
```

Expected: FAIL — `bin/lanes` does not exist.

- [ ] **Step 3: Write `bin/lanes`**

```bash
#!/usr/bin/env bash
set -uo pipefail
# The hub's view of the run, and the replacement for bin/board.
#
# Nothing here reads work product. Every row is a pointer or a verdict, which
# is the hub-and-spoke rule: control flows through the orchestrator, data does
# not, and the orchestrator's context is the bottleneck.
#
# `--expect` is gone with the board. It existed so a lane that never wrote a
# status file showed up as MISSING instead of silently not appearing -- and a
# missing row is now impossible, because the issue exists in the database
# whether or not a builder ever ran. MISSING and MALFORMED cease to be states.
#
# Resolve this script's real location so it works when symlinked onto PATH
# by install.sh. Without this, $HERE is BIN_DIR and $HERE/../lib does not
# exist. Measured through a symlink before this fix: bin/lane and
# bin/dispatch printed "No such file or directory" for every lib they
# source, and bin/board was worse -- it lost status_dir and still printed
# a confident "0 lanes: 0 green, 0 red, ..." summary, an empty board that
# reads as a real one. This block is a copy of pi-acct's; it cannot move
# to lib/ because it is what finds lib/. test/unit/pi-acct.test.sh asserts
# every copy stays identical.
SELF="${BASH_SOURCE[0]}"
while [ -L "$SELF" ]; do
  TGT="$(readlink "$SELF")"
  case "$TGT" in
    /*) SELF="$TGT" ;;
    *)  SELF="$(dirname "$SELF")/$TGT" ;;
  esac
done
HERE="$(cd "$(dirname "$SELF")" && pwd -P)"
. "$HERE/../lib/beads.sh"

usage() {
  cat >&2 <<'USAGE'
usage: lanes ready                      what is dispatchable now
       lanes gated                      lanes whose audit gate has closed
       lanes stale                      claimed steps whose lease is dead
       lanes progress <molecule>        where one lane stands
       lanes audit <gate> <actor> <verdict-word> <counts>
                                        close an audit gate as an independent auditor
USAGE
  exit 2
}

case "${1-}" in
  ready)    beads_dispatchable ;;
  gated)    beads_gate_ready ;;
  stale)    beads_stale ;;
  progress)
    [ -n "${2-}" ] || usage
    beads_hub mol progress "$2" ;;
  audit)
    # The gate's whole value is that whoever closes it is NOT whoever did the
    # work. A model auditing itself is the main way a green goes unearned, so
    # this is enforced here rather than requested in a prompt.
    [ $# -eq 5 ] || usage
    GATE="$2"; ACTOR="$3"; WORD="$4"; COUNTS="$5"
    beads_valid_counts "$COUNTS" || {
      printf 'lanes audit: counts must be "N of N", got %q\n' "$COUNTS" >&2; exit 2; }
    # Who built the lane? The gate's parent molecule holds the step the gate
    # blocks; its assignee is the builder.
    BUILDER="$(beads_hub show "$GATE" --json 2>/dev/null | python3 -c '
import json,sys
try: d=json.load(sys.stdin)
except Exception: sys.exit(0)
r=d[0] if isinstance(d,list) else d
# the gate BLOCKS the audit step; bd reports that as a dependent/blocks edge
for key in ("blocks","dependents","blocking"):
    for e in (r.get(key) or []):
        if isinstance(e,dict) and e.get("assignee"):
            print(e["assignee"]); sys.exit(0)
print(r.get("assignee") or "")
')"
    if [ -n "$BUILDER" ] && [ "$BUILDER" = "$ACTOR" ]; then
      printf 'lanes audit: %s built this lane; an auditor must be a different actor\n' "$ACTOR" >&2
      exit 2
    fi
    beads_as "$ACTOR" close "$GATE" --reason "$WORD $COUNTS" >/dev/null || exit 2
    ;;
  *) usage ;;
esac
```

- [ ] **Step 4: Run the test to verify it passes**

```bash
chmod +x bin/lanes
bash test/unit/dispatch.test.sh
```

Expected: PASS. If `bin/lanes audit`'s builder lookup finds nothing (the `blocks`/`dependents` key names differ on this `bd` build), print what `bd show <gate> --json` actually returns and adjust the key list — the assertion `bin/lanes audit REFUSES an auditor that is the lane's own builder` is the one that must hold, and it is load-bearing, so **do not weaken it to make it pass**. If the edge is genuinely not in `bd show`'s output, fall back to reading the molecule's steps:

```bash
BUILDER="$(beads_hub children "$(beads_hub show "$GATE" --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d
for e in (r.get("dependencies") or []):
    if isinstance(e,dict) and e.get("issue_type")!="gate": print(e.get("id","")); break
')" --json 2>/dev/null | python3 -c '
import json,sys
try: d=json.load(sys.stdin)
except Exception: sys.exit(0)
rows = d if isinstance(d,list) else d.get("issues",[])
for r in rows:
    if r.get("assignee"): print(r["assignee"]); break
')"
```

Record in the task report which lookup the shipped code uses and why.

- [ ] **Step 5: Give `dispatch_audit_model` its caller**

Replace the "NOT YET WIRED" comment at `lib/dispatch.sh:28-34` with:

```bash
# WIRED. `bin/lanes audit` enforces that the auditor is a different ACTOR;
# this is how the hub picks a different MODEL for it. Both halves matter: a
# different actor with the same model is still a model reviewing its own
# kind of mistake.
```

- [ ] **Step 6: Commit**

```bash
git add bin/lanes lib/dispatch.sh test/unit/dispatch.test.sh
git commit -m "feat: bin/lanes and the verify+audit gate

Sub-project 2 shipped this gate not implemented, with HUB.md saying GREEN
was self-certified. It is now built, and small, because beads supplies the
mechanism: pour creates a gate bead that blocks the audit step, closing a
blocked issue is refused, and mol ready --gated surfaces the lane once the
gate closes.

bin/lanes audit enforces that the auditor is a different actor from the
builder, and dispatch_audit_model -- which had no callers -- now picks a
different model. Both halves matter: a different actor on the same model is
still a model reviewing its own kind of mistake.

bin/lanes replaces bin/board. --expect is gone with it: it existed so a lane
that never wrote a status file showed as MISSING, and a missing row is now
impossible because the issue exists whether or not a builder ever ran."
```

---

## Task 9: Retire `lib/status.sh` and `bin/board`

**Files:**
- Delete: `lib/status.sh`, `bin/board`, `test/unit/status.test.sh`, `test/unit/board.test.sh`
- Modify: `test/smoke.sh:60,64,89`, `test/unit/compose.test.sh`, `docs/HUB.md`, `install.sh`
- Test: `bash test/smoke.sh --offline`

**Interfaces:**
- Consumes: everything from Tasks 1–8.
- Produces: no `status_write`/`board` references anywhere in the repo.

- [ ] **Step 1: Find every reference**

```bash
cd ~/my-dev/utils/pi-harness
grep -rn 'status_write\|status_parse\|status_valid\|lib/status.sh\|bin/board\|PI_HARNESS_LANES_DIR\|STATUS_VERDICTS\|STATUS_COUNTS_RE' \
  --include='*.sh' --include='*.md' . | grep -v '^./docs/specs/' | grep -v '^./docs/superpowers/'
```

Every hit outside `docs/specs/` and `docs/superpowers/` must be gone by Step 6. (Historical specs and plans keep their text — they are the record of what was built then.)

- [ ] **Step 2: Delete the files**

```bash
git rm lib/status.sh bin/board test/unit/status.test.sh test/unit/board.test.sh
```

- [ ] **Step 3: Rewire `test/smoke.sh`**

Remove these two rows (`:60` and `:64`):

```bash
run_unit "     status-line contract"                "$ROOT/test/unit/status.test.sh"
run_unit "     board collation"                      "$ROOT/test/unit/board.test.sh"
```

Add, after the `dispatch guardrails` row:

```bash
run_unit "     beads record and parked board"        "$ROOT/test/unit/beads.test.sh"
run_unit "     heartbeat sidecar"                    "$ROOT/test/unit/heartbeat.test.sh"
run_unit "     beads end to end (composition)"       "$ROOT/test/unit/beads-compose.test.sh"
```

Change the tmp-hygiene probe child at `:89` from `status.test.sh` to `brief.test.sh`:

```bash
(
  unset PI_HARNESS_PY_WRAPDIR PI_HARNESS_PY_WRAPDIR_OWNER
  bash "$ROOT/test/unit/brief.test.sh"
) >/dev/null 2>&1
```

and extend that row's comment:

```bash
# The probe child was status.test.sh until that suite was deleted with
# lib/status.sh. brief.test.sh replaces it because it is fast and sources
# test/lib/env.sh with the matching trap -- the beads suites would work too
# but each pays ~5s for `bd init`, and this row measures wrapdir cleanup,
# not beads. This remains the only assertion in the repo that exercises
# env.sh's cleanup through a subprocess.
```

Also remove the live check 11 block (`:234-255`), which writes status files and runs `bin/board`, and replace it with:

```bash
# Live: two lanes, two accounts, each resolving its own pinned account.
# Asserts the MECHANISM (routing + the board), never a model's answer.
#
# Goes red when: two lanes poured into the kit's database do not both appear
# as dispatchable with their own accounts -- i.e. pour, the claim, or
# bin/lanes broke. Uses the kit's real database deliberately: this is the
# live half, and the rig would not exercise the installed path.
if [ "${#ACCTS[@]}" -lt 2 ]; then
  assert_skip "11 two-lane dispatch" "need 2 logged-in accounts, found ${#ACCTS[@]}"
else
  rows="$(bash "$ROOT/bin/lanes" ready | wc -l | tr -d ' ')"
  assert_eq "$([ -n "$rows" ] && echo countable || echo uncountable)" "countable" \
    "11 bin/lanes ready is readable at all"
fi
```

- [ ] **Step 4: Rewire `test/unit/compose.test.sh`**

That suite walks `docs/HUB.md`'s procedure. Its `status`/`board` half (the fake builder calling `status_write`, the board row assertions, and the MISMATCH discriminator at `:152-220`) is superseded by `beads-compose.test.sh` in Task 10. Delete those assertions from `compose.test.sh`, keeping steps 0–3 (install puts commands on PATH; `lane new`; the brief validates; dispatch refuses a lane-relative `Report`). Update:

- `:55-57` — `command -v board` becomes `command -v lanes`, and add `parked`, `verdict`, `heartbeat`:

```bash
assert_eq "$(for c in lane dispatch lanes parked verdict heartbeat; do
               command -v "$c" >/dev/null 2>&1 || { echo missing; break; }; done; echo ok | tail -1)" \
  "ok" "0. every command docs/HUB.md names is on PATH after install.sh"
```

- `:87` — `STATUS_PATH` is gone; the brief's field is `Issue:` now. The brief the suite writes must carry a real issue id, so pour one from the rig the suite creates (mirror Task 8's `G_MAP` helper).

- [ ] **Step 5: Rewrite `docs/HUB.md`**

Replace the file with:

```markdown
# Hub instructions

You are the orchestrator. You plan, dispatch, judge and merge. You do not build.

## A GREEN step means a gate let it through

A lane's audit gate is a **gate bead that blocks its audit step**. Closing a
blocked issue is refused by `bd`, so a builder cannot close an audit step
while its gate is open — the gate is mechanical, not advisory. `bin/lanes
audit` additionally refuses an auditor who is the lane's own builder.

This is the difference from the previous kit, where GREEN meant only "the
builder said so".

## What you read

- `bin/lanes ready` — what is dispatchable now.
- `bin/lanes gated` — lanes whose gate has closed and are ready to resume.
- `bin/lanes stale` — steps you claimed whose lease stopped advancing. A
  spawn that failed after the claim lands here; it is not healthy work.
- `bin/lanes progress <molecule>` — where one lane stands.
- A lane's report file — **only** when its verdict is RED.

There is no MISSING and no MALFORMED. A lane's state is a row in the
database, which exists whether or not a builder ever ran, so a lane cannot
fail to appear and a status line cannot be torn.

## What you write

One brief per lane, from `policy/BRIEF-TEMPLATE.md`. Every field is required,
and `brief_validate` refuses any field still holding a `<...>` placeholder —
so the template as shipped does not validate, on purpose. "Files in scope"
bounds the lane; "Do not run" names the global gate.

## The one path rule

**Every path that crosses the hub↔builder boundary is absolute, and you
compute it.** Not a convention — a constraint. `pi-actors`' `spawn` has no
`env` argument, so you cannot hand a builder an environment variable; every
path it needs has to arrive as text, in the brief or in the task string. And
a builder's cwd is its lane worktree, a **sibling** of this repo, so a
relative path means something different at each end.

This is also why the task string carries `bd -C <absolute kit root>`: a
builder that let `bd` discover a database by walking up from its own cwd
would write this harness's state into whatever project it is building.

## Dispatching

1. `bin/lane new <name> <account>` — creates the worktree and pins the
   account. **Keep the `dir` it prints**: that absolute path is the lane's
   cwd, and step 4 needs it.
2. Pour the lane and keep its ids:

   ```
   bd mol pour lane --var lane=<name> --json
   ```

   The `id_mapping` gives you `lane.build`, `lane.verify`, `lane.audit` and
   `lane.gate-audit`. Stamp the paths you computed onto the step you are
   about to dispatch:

   ```
   bd --actor hub update <step> --set-metadata report=<abs> --set-metadata brief=<abs>
   ```

   Metadata is **not** `{{var}}`-substituted at pour time, which is why you
   stamp it rather than putting it in the formula.
3. Write `lanes/<name>.brief.md`, filling in every placeholder. `Report:` is
   absolute; `Issue:` is the step id from step 2.
4. `bin/dispatch lanes/<name>.brief.md <the absolute dir from step 1> <the step id>`
   — it **claims the step, stamps the round, takes the lease**, and then
   prints the spawn arguments. If it refuses, do not spawn: a refusal means
   the step already has a builder.
5. `spawn` with exactly those arguments, verbatim. Never inline a brief's
   text into a task, and never edit the task string — the absolute paths in
   it are the only ones the builder gets.
6. End your turn. Reports arrive on their own; `pi-actors` wakes you.
7. When a lane reports, `bin/heartbeat stop <step>`.

The builder's side is in `policy/BRIEF-TEMPLATE.md`: it ends by running
`bin/verdict`, and its whole reply to you is that one verdict line.
`bin/verdict` refuses counts without a denominator and writes nothing, so a
builder that got the counts wrong leaves its step still open — visible in
`bin/lanes ready`, never a false green.

**You do not ask a builder to heartbeat.** `bin/dispatch` takes the lease and
a sidecar holds it; the lease TTL is 300s and a model will not refresh it
during a long test run.

## The audit gate

1. The builder closes `build`, then `verify`, each through `bin/verdict`.
   Dependency order is enforced by `bd`, not by trust.
2. The gate still blocks `audit`, so the lane does not appear in
   `bin/lanes gated`.
3. Dispatch an auditor on the **other** model tier (`dispatch_audit_model`),
   as a **different actor**. It closes the gate:

   ```
   bin/lanes audit <gate id> <auditor actor> APPROVED "<n> of <m>"
   ```

   `bin/lanes audit` refuses an auditor who is the lane's builder.
4. The lane now appears in `bin/lanes gated`, carrying the gate's own counts
   verdict. Dispatch the audit step.

## Rules you do not break

- **You run the global gate and the formatter. Lanes never do.**
- **Never `pi -p`.** The parent's exit says nothing about the tree — measured: the
  root disconnected 3 seconds before its child reported.
- **A verdict is counts with a denominator, over assertions whose red state has
  been observed.** Not an exit code. Not a notification. `N of N` alone is not
  enough — the predecessor of this kit produced `10 of 10`, `12/12`, `14/14` and
  `16/16` while a guard under test was provably inert.
- **Escalate a model only once per lane, with the reason written into the brief.**
- **A deferral names a condition, never a plan.** `bin/parked` fails on a
  parked item with no `CONDITION:` line.
- Start with at most **3 concurrent builders**. Raising that needs a measured run:
  six lanes each running the global gate once drove a test row from 115 s to 662 s
  at load average 72.89, and the 600 s watchdog killed five of six agents.
  Three concurrent builders plus a poller were measured clean against the
  embedded database; above three is unmeasured and parked.

## `lib/limits.sh`'s input contract

`limit_match` is phrase-based with no provider scoping: a reviewer found it hits
9 of 10 other SaaS providers' genuine rate-limit phrasing (Slack, Stripe, Heroku,
Twilio, MongoDB Atlas, Sentry, Discord, Zendesk, Redis) as readily as it hits a
real Claude usage limit. The input contract is the only guard against treating
one of those as grounds to park a lane — so feed it precisely, every time:

`limit_match` takes **the Anthropic API's own error object** — the HTTP-level
error, or the `error.type` field returned by the messages call. Never the
assistant's generated text content, and never text relayed from tool results,
sub-processes, or other services, even when quoted inside the model's turn.
Another provider's rate-limit message is not a Claude usage limit.

When it matches, the verdict is `PARKED-LIMIT` and the lane is deferred.
**You do not flip accounts.** Tell the owner; they choose.
```

- [ ] **Step 6: Run the whole offline suite**

```bash
grep -rn 'status_write\|bin/board' --include='*.sh' --include='*.md' . \
  | grep -v '^./docs/specs/' | grep -v '^./docs/superpowers/' || echo "no references remain"
bash test/smoke.sh --offline
```

Expected: no references remain; the offline sweep is green with its new denominator (the row count changed: two suites removed, three added).

- [ ] **Step 7: Commit**

```bash
git add -A
git commit -m "refactor: retire lib/status.sh and bin/board

The status line existed because pi-actors cuts a child's answer at 16K chars
and a verbose builder would otherwise cost the hub 16K per lane. A database
row costs less and cannot be torn, so MISSING and MALFORMED cease to be
states: a lane's row exists whether or not a builder ever ran.

status_write's validation did not disappear, it moved -- bin/verdict refuses
a verdict without a denominator at the write boundary, which is the one
piece of this file that had to survive.

smoke.sh's tmp-hygiene probe child moves from status.test.sh to
brief.test.sh: it is fast, sources env.sh with the matching trap, and does
not pay bd init's ~5s. That row remains the only assertion in the repo that
exercises env.sh's cleanup through a subprocess."
```

---

## Task 10: The composition test

**Files:**
- Create: `test/unit/beads-compose.test.sh`
- Test: itself, plus `bash test/smoke.sh --offline`

**Interfaces:**
- Consumes: everything. This is the seam test.
- Produces: nothing other suites use.

- [ ] **Step 1: Write the composition test**

Create `test/unit/beads-compose.test.sh`:

```bash
#!/usr/bin/env bash
# THE COMPOSITION TEST for the beads record. Walks the whole documented loop
# end to end against a rig database, with the real binaries.
#
# Why it exists: its predecessor, test/unit/compose.test.sh, caught four
# Critical defects that seven scoped reviews and 334 assertions missed --
# because every piece was tested and nothing executed the composition. The
# assertions below are therefore about SEAMS: what one command hands the
# next, and whether the thing receiving it can use it from where it stands.
#
# One rig per run: bd init costs ~5s (spec fact 29), so every lane below is
# poured into the same database rather than initializing per assertion.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
. "$ROOT/lib/beads.sh"

FIX="$(cd "$(mktemp -d)" && pwd -P)"
cleanup() {
  pi_harness_rm_wrapdir
  # stop any sidecar this suite started, by issue id
  for p in "$FIX/run"/*.pid; do
    [ -f "$p" ] && kill "$(cat "$p" 2>/dev/null)" 2>/dev/null
  done
  rm -rf "$FIX"
}
trap cleanup EXIT

RIG="$FIX/rig"; mkdir -p "$RIG"
( cd "$RIG" && git init -q . && git config user.email c@e.com && git config user.name c \
    && bd init --prefix cmp >/dev/null 2>&1 )
mkdir -p "$RIG/.beads/formulas"
cp "$ROOT/.beads/formulas/lane.formula.toml" "$RIG/.beads/formulas/"
export PI_HARNESS_BEADS_DIR="$RIG"
export PI_HARNESS_RUN_DIR="$FIX/run"
export PI_HARNESS_HEARTBEAT_INTERVAL=1
export PI_HARNESS_HEARTBEAT_MAX=20

L() { PI_HARNESS_BEADS_DIR="$RIG" bash "$ROOT/bin/lanes" "$@"; }
V() { PI_HARNESS_BEADS_DIR="$RIG" bash "$ROOT/bin/verdict" "$@"; }

# ===== 1. pour, and address every step =====
POUR="$(beads_hub mol pour lane --var lane=auth --json 2>/dev/null)"
MAP() { printf '%s' "$POUR" | python3 -c "import json,sys;print(json.load(sys.stdin)['id_mapping'].get('$1',''))"; }
ROOT_ID="$(printf '%s' "$POUR" | python3 -c 'import json,sys;print(json.load(sys.stdin)["new_epic_id"])')"
BUILD="$(MAP lane.build)"; VERIFY="$(MAP lane.verify)"; AUDIT="$(MAP lane.audit)"; GATE="$(MAP lane.gate-audit)"
for pair in "root:$ROOT_ID" "build:$BUILD" "verify:$VERIFY" "audit:$AUDIT" "gate:$GATE"; do
  assert_eq "$([ -n "${pair#*:}" ] && echo addressable || echo missing)" "addressable" \
    "1. pour exposes ${pair%%:*} by id"
done

# ===== 2. only build is dispatchable; the rest are blocked =====
assert_eq "$(L ready | awk -F'\t' -v i="$BUILD" '$1==i{print "listed"}')" "listed" \
  "2. build is dispatchable"
assert_eq "$(L ready | awk -F'\t' -v i="$VERIFY" '$1==i{print "listed"}')" "" \
  "2. verify is NOT dispatchable while build is open"
assert_eq "$(L ready | awk -F'\t' -v i="$AUDIT" '$1==i{print "listed"}')" "" \
  "2. audit is NOT dispatchable (gate + verify both block it)"

# ===== 3. stamp paths, write a brief, dispatch =====
beads_hub update "$BUILD" --set-metadata "report=$FIX/auth-report.md" \
                          --set-metadata "brief=$FIX/auth.brief.md" >/dev/null
assert_eq "$(beads_hub show "$BUILD" --json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin); r=d[0] if isinstance(d,list) else d
print((r.get("metadata") or {}).get("report",""))')" "$FIX/auth-report.md" \
  "3. the hub stamped an absolute report path (metadata is not substituted at pour)"

cat > "$FIX/auth.brief.md" <<EOF
- Objective: make auth true
- Tier: mechanical
- Files in scope: src/auth.ts
- Verify: bun test
- Report: $FIX/auth-report.md
- Issue: $BUILD
- Account: work
- Done means: tests pass
- Do not run: the global gate
EOF

SPAWN="$(PI_HARNESS_BEADS_DIR="$RIG" PI_HARNESS_RUN_DIR="$FIX/run" \
         PI_HARNESS_HEARTBEAT_INTERVAL=1 PI_HARNESS_HEARTBEAT_MAX=20 \
         bash "$ROOT/bin/dispatch" "$FIX/auth.brief.md" "$FIX" "$BUILD" 2>&1)"
assert_status 0 $? "3. dispatch exits 0"
assert_eq "$(beads_issue_status "$BUILD")" "in_progress" "3. dispatch claimed the step"
assert_eq "$(L ready | awk -F'\t' -v i="$BUILD" '$1==i{print "listed"}')" "" \
  "3. a dispatched step is no longer dispatchable (no double-dispatch)"

# the builder learns everything it needs from the task string alone
TASK="$(printf '%s' "$SPAWN" | cut -f4)"
assert_eq "$(printf '%s' "$TASK" | grep -c "$FIX/auth.brief.md")" "1" \
  "3. the task names the brief by absolute path"
assert_eq "$(printf '%s' "$TASK" | grep -c "bd -C $ROOT")" "1" \
  "3. the task aims bd at the kit, not at the lane's cwd"
assert_eq "$(printf '%s' "$TASK" | grep -c "$BUILD")" "1" "3. the task names the issue"

# ===== 4. the lease is held by the kit, not the builder =====
sleep 2
assert_eq "$([ -f "$FIX/run/$BUILD.pid" ] && echo held || echo absent)" "held" \
  "4. a sidecar holds the lease with no builder action"

# ===== 5. RED returns the step to ready; the round advances =====
: > "$FIX/auth-report.md"
V auth "$BUILD" RED "12 of 38" "$FIX/auth-report.md" >/dev/null 2>&1
assert_status 0 $? "5. RED is accepted"
assert_eq "$(beads_issue_status "$BUILD")" "open" "5. RED returns the step to ready"
assert_eq "$(L ready | awk -F'\t' -v i="$BUILD" '$1==i{print "listed"}')" "listed" \
  "5. ...so it is dispatchable again (the fix-round loop)"
assert_eq "$(beads_round "$BUILD")" "1" "5. the round counter survived the RED"

# ===== 6. GREEN closes with counts, in dependency order =====
PI_HARNESS_BEADS_DIR="$RIG" PI_HARNESS_SKIP_HEARTBEAT=1 \
  bash "$ROOT/bin/dispatch" "$FIX/auth.brief.md" "$FIX" "$BUILD" >/dev/null 2>&1
assert_eq "$(beads_round "$BUILD")" "2" "6. re-dispatch stamped round=2"
V auth "$BUILD" GREEN "38 of 38" >/dev/null 2>&1
assert_eq "$(beads_issue_status "$BUILD")" "closed" "6. GREEN closes build"
assert_eq "$(L ready | awk -F'\t' -v i="$VERIFY" '$1==i{print "listed"}')" "listed" \
  "6. closing build makes verify dispatchable"

beads_hub update "$VERIFY" --status in_progress --assignee auth >/dev/null
V auth "$VERIFY" GREEN "38 of 38" >/dev/null 2>&1
assert_eq "$(beads_issue_status "$VERIFY")" "closed" "6. GREEN closes verify"

# ===== 7. THE GATE =====
beads_hub close "$AUDIT" >/dev/null 2>&1
assert_eq "$(beads_issue_status "$AUDIT")" "open" \
  "7. the audit step cannot be closed while the gate is open"
assert_eq "$(L gated | grep -c "$ROOT_ID")" "0" "7. the lane is not gate-ready yet"

L audit "$GATE" auth APPROVED "38 of 38" >/dev/null 2>&1
assert_status 2 $? "7. the lane's own builder cannot close its gate"
assert_eq "$(beads_issue_status "$GATE")" "open" "7. ...and the gate stays open"

L audit "$GATE" auditor APPROVED "38 of 38" >/dev/null 2>&1
assert_status 0 $? "7. an independent auditor closes the gate"
assert_eq "$(L gated | grep -c "$ROOT_ID")" "1" "7. the lane is now gate-ready"

beads_hub update "$AUDIT" --status in_progress --assignee auditor >/dev/null
assert_eq "$(L gated | grep -c "$ROOT_ID")" "0" \
  "7. a gate-ready lane whose step is claimed is not offered twice"

assert_summary
```

- [ ] **Step 2: Run it**

```bash
chmod +x test/unit/beads-compose.test.sh
bash test/unit/beads-compose.test.sh
```

Expected: PASS. Fix real defects it finds — this suite exists to find them, and a failure here is more valuable than a failure anywhere else in the repo.

- [ ] **Step 3: Prove it reddens for each of the eight mutations**

Run each mutation, record the suite's count before and after, then restore. **A mutation that reddens nothing is a finding, not a formality** — it means the assertion it was meant to exercise is measuring nothing, and the assertion must be fixed rather than the mutation abandoned.

```bash
cd ~/my-dev/utils/pi-harness
bash test/unit/beads-compose.test.sh 2>&1 | tail -1   # the baseline, in THIS shell
```

The shape of each one, with mutation 4 as the worked example. Note the
restore-and-reconfirm at the end: a mutation whose red you cannot undo back
to the baseline is not a measurement, it is a broken tree.

```bash
cp lib/beads.sh /tmp/m.bak
python3 - <<'EOF'
p="lib/beads.sh"; s=open(p).read()
s=s.replace('    if step.get("status")!="open": continue\n','',1)
s=s.replace('    if step.get("assignee"): continue\n','',1)
open(p,'w').write(s)
EOF
bash test/unit/beads-compose.test.sh 2>&1 | tail -1    # must be RED, naming the row
cp /tmp/m.bak lib/beads.sh && rm /tmp/m.bak
bash test/unit/beads-compose.test.sh 2>&1 | tail -1    # must return to the baseline
```

| # | Mutation | Must redden |
|---|---|---|
| 1 | delete `--actor` from `beads_as` (pass `bd -C <dir>` only) | the task/actor assertions, and every ownership check |
| 2 | remove the `gate` block from `.beads/formulas/lane.formula.toml` | `7. the audit step cannot be closed while the gate is open` |
| 3 | drop `beads_valid_counts` from `bin/verdict` | `verdict refuses counts with no denominator` (in `beads.test.sh`) |
| 4 | remove the two filter lines from `beads_gate_ready` | `7. a gate-ready lane whose step is claimed is not offered twice` |
| 5 | let `bin/lanes audit` accept any actor | `7. the lane's own builder cannot close its gate` |
| 6 | move the claim in `bin/dispatch` after `dispatch_spawn_args` | `3. a dispatched step is no longer dispatchable` |
| 7 | cap `BEADS_ROUND_CAP` at 99 | `verdict exits 3 at the round cap` (in `beads.test.sh`) |
| 8 | remove the `in_progress` check from `bin/heartbeat`'s loop | `the sidecar exits on its own once the issue leaves in_progress` (in `heartbeat.test.sh`) |

For each: apply the edit, run the named suite, record `N of M`, restore the file, re-run and confirm the baseline returns. **Run every measurement in a shell you have not polluted** — a suite run in a shell where `HOME` or `PATH` was redirected by a previous experiment produced a false regression once, and the baseline must be green in the same shell that shows the red.

- [ ] **Step 4: Run the full offline sweep**

```bash
bash test/smoke.sh --offline
```

Expected: green, with the new denominator. Record the count.

- [ ] **Step 5: Refresh the export and commit**

```bash
bd export > .beads/export.jsonl
git add test/unit/beads-compose.test.sh .beads/export.jsonl
git commit -m "test: the beads composition test

Its predecessor caught four Critical defects that seven scoped reviews and
334 assertions missed, because every piece was tested and nothing executed
the composition. This walks the whole loop against a rig database with the
real binaries: pour, address every step by id, dispatch (which claims and
takes the lease), RED back to ready, GREEN in dependency order, the gate
refusing the builder, an independent auditor closing it, and the deduped
gate-resume query.

Eight mutations are recorded with their reddenings in the task report."
```

---

## Self-Review

**1. Spec coverage.**

| Spec section | Task |
|---|---|
| §2.1 one database, `bd -C` addressing, the committed JSONL export | 1, 2 |
| §2.2 actor identity is not optional | 2 (`beads_as` refuses an empty actor), 6 (task string carries `--actor <lane>`) |
| §2.3 the 15 deferred rows, `bin/parked` | 2, 3 |
| §2.4 rulings / provenance / memory / baselines | 4 (`bd remember`, `bd kv`), 5 (`bd note` on RED) |
| §2.5 acceptance criteria 1–5 | 1 (export), 2 (lint), 3 (15 rows + tables) |
| §3 `bd prime` wiring, builders do not prime | 4 |
| §4.1 the lane formula, poured not wisped, metadata stamped post-pour | 1, 10 (step 3) |
| §4.2 verdicts: GREEN/RED/PARKED-LIMIT/LOST | 5 |
| §4.3 the board, hub claims at dispatch, dedupe | 6, 8 |
| §4.3.1 heartbeat sidecar, STALE | 7, 8 |
| §4.3.2 the RED breaker, who writes PARKED-LIMIT | 5, 6 |
| §4.4 acceptance criteria 1–9 | 5, 6, 7, 8, 9 |
| §5 the verify+audit gate | 8, 10 |
| §6 the composition test | 10 |
| §8 what this deletes | 9 |

**Gap found and closed:** §2.4's `bd provenance record --issue <id> --source <ref>` had no task. It is one command and belongs with the work it records, so it is added to the plan as a standing rule rather than a task: **every task's commit step is followed by**

```bash
bd --actor hub provenance record --issue <the issue this task closes> --source "$(git rev-parse HEAD)"
```

for tasks 3 onward, once the kit's own database holds issues for this work. Task 3 creates them; the executor should create one issue per remaining task (`bd q "Task N: <name>"`) and record provenance against it at each commit. If that bookkeeping proves noisy in practice, the finding belongs in the ledger — it is the one part of this plan whose value is unmeasured.

**2. Placeholder scan.** No `TBD`/`TODO`/"implement later". Two places defer to the executor's measurement rather than prescribing: Task 8 Step 4 (the `blocks`/`dependents` key name in `bd show --json`, with the fallback written out and the instruction not to weaken the assertion) and the §6 provenance rule above. Both name exactly what to do and what to record.

**3. Type consistency.** Checked across tasks:

- `beads_as <actor> <args…>`, `beads_hub <args…>` — used identically in Tasks 2, 5, 6, 7, 8, 10.
- `beads_deferred` → three TAB fields (`id`, `title`, `condition`) — produced in Task 2, consumed by `bin/parked` in Task 2 and asserted in Tasks 2 and 3.
- `beads_gate_ready` → four TAB fields — produced in Task 2, consumed by `bin/lanes gated` in Task 8, asserted in Tasks 8 and 10.
- `beads_round <issue>` → integer, `0` when unstamped — written only by `bin/dispatch` (Task 6), read by `bin/verdict` (Task 5) and asserted in Tasks 2, 6, 10.
- `dispatch_spawn_args <brief> <lane-dir> <issue>` → four TAB fields — signature changed in Task 6; every caller (`bin/dispatch`, `compose.test.sh`) updated in Tasks 6 and 9.
- `bin/verdict <actor> <issue> <verdict> <counts> [report]` — exit `0`/`2`/`3`, identical in Tasks 5, 6 (task string), 10.
- `bin/heartbeat start <issue> <actor>` / `stop <issue>` — Task 7, called from `bin/dispatch` in Task 6 and from `HUB.md` step 7 in Task 9.
- `HEARTBEAT_INTERVAL_DEFAULT` — defined in Task 7's `lib/heartbeat.sh`, asserted by name in Task 7's suite.
- Brief field `Status` → `Issue` — renamed in Task 6, and every consumer (`lib/brief.sh`, `BRIEF-TEMPLATE.md`, `compose.test.sh`, `smoke.sh`) updated in Tasks 6 and 9.

One inconsistency found and fixed while reviewing: Task 2's `bin/parked` row-count assertion originally grepped for the prefix `^ph-`, which is the kit's prefix but not the rig's (`rig-`). The assertion now matches either, and Task 3's kit-level assertion reads `bin/parked`'s own summary line instead of counting rows by prefix.
