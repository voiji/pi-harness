# Beads as the pi-harness record — design

**Date:** 2026-11-19
**Status:** proposed
**Scope:** sub-projects 1–4 as one spec (the owner's instruction: "1-4 as one spec")
**Supersedes:** the deferred tables of
`docs/specs/2026-11-12-pi-harness-baseline-design.md` and
`docs/specs/2026-11-18-orchestrator-kit-design.md`; the status-line contract
of `lib/status.sh` and the collator `bin/board`.
**Tooling floor:** `bd` 1.3.4 (Homebrew), dolt 2.7.4.

---

## 0. What changes, in one paragraph

pi-harness currently keeps its record in three places that cannot check each
other: deferred work in two markdown tables, lane state in one-line
`.status` files collated by `bin/board`, and rulings in an SDD ledger that
was deleted at the finish step — losing 31 rulings as prose. This replaces
all three with one substrate. Beads owns state, dependencies, gates,
discovery and memory. pi-harness keeps execution: `bd sling` is advertised
by `bd mol ready`'s own output but **does not exist in 1.3.4** (§1, fact 11),
so `bin/dispatch` remains the only thing that starts a builder. That is the
integration boundary, and it is measured rather than assumed.

The four sections below are in dependency order. Each has its own
acceptance criteria so `writing-plans` can cut plans at the seams.

---

## 1. Measured facts

Every row was produced in this session against an isolated rig
(`scratchpad/formula-rig`, prefix `rig2`, own embedded dolt). No row touched
the owner's real stores — pdfleap's 135 issues or `~/.beads`. "Measured"
means a command was run and its output read; "read from source" means a help
or schema surface was read but the behaviour was not exercised.

| # | Fact | How |
|---|---|---|
| 1 | `bd` resolves the main checkout's database from inside a sibling worktree — `pdfleap-gatecache` → `…/pdfleap/.beads/embeddeddolt`, `bd count` 135 both ways | measured (prior spike) |
| 2 | 1.3.4 ships `cook`, `mol`, `formula` as top-level verbs; `--dolt-auto-commit` names `bd mol bond/pour/squash`, `bd mol wisp create`, `bd mol burn` as explicit commit points | measured |
| 3 | Formula search paths: `<resolved-beads-dir>/formulas/`, `<checkout-root>/.beads/formulas/`, `~/.beads/formulas/`, `$GT_ROOT/.beads/formulas/`. A `.formula.toml` dropped into the first is found by `bd formula list` immediately | measured |
| 4 | `bd mol pour <formula> --var k=v` cooks inline — no separate `cook` step. It created 5 issues from a 3-step formula: root + 3 steps + **one hidden gate bead** not shown by `bd list` or `bd children` | measured |
| 5 | A step's `gate` makes pour create a gate bead that appears in the gated step's `DEPENDS ON` alongside its `needs`. `bd gate list` shows it with its timeout | measured |
| 6 | Step `metadata` is **not** `{{var}}`-substituted at pour time, while `title` is. `brief = "/abs/briefs/{{lane}}.md"` arrived verbatim. The schema only promises substitution for title/description/notes/assignee | measured |
| 7 | `bd update <id> --set-metadata k=v` (repeatable) sets metadata post-pour — the workaround for fact 6 | read from source (flag present) |
| 8 | **Closing a blocked issue is refused:** `cannot close blocked issue: X is blocked by [Y] (use --force to override)`, exit 1, status unchanged. A builder cannot close a gated step out of order | measured |
| 9 | `bd close <id> --reason "GREEN 38 of 38"` round-trips the string verbatim into `close_reason`, and that field appears in `mol ready --gated --json` as `closed_gate.close_reason` | measured |
| 10 | `bd mol ready --gated --json` returns `{count, molecules:[{molecule_id, molecule_title, closed_gate, ready_step}], schema_version:1}` — pointers and verdicts only, no work product. It surfaces a molecule only when the gate is closed **and** the gated step's other dependencies are satisfied | measured |
| 11 | **`bd mol ready`'s output tells you to run `bd sling <agent> --mol <id>`. `bd sling` does not exist in 1.3.4** (`unknown command "sling"`) | measured |
| 12 | Claiming the ready step (`--status in_progress --assignee auditor`) does **not** remove the molecule from `mol ready --gated` — count stayed 1 — despite the help text claiming it excludes molecules "no agent currently has hooked" | measured |
| 13 | 3 concurrent builders heartbeating as themselves (25 tight-loop writes each) plus a hub polling `bd ready --json` 25×: **100 operations, 0 non-zero exits, empty stderr**, 25 `lease refreshed` lines each, distinct per-owner lease timestamps. Embedded dolt needs no `bd serve` at 3 builders | measured |
| 14 | Only the owner may heartbeat: `bd --actor b1 heartbeat <b2's issue>` → `issue already claimed by b2`, exit 1 | measured (negative control) |
| 15 | `bd -C <abs path>` works from an unrelated cwd: `bd -C <rig> count` → 15, `bd -C <rig> ready --json` → 1 issue | measured |
| 16 | `bd mol pour <absolute file path>` is **refused** (`not found as formula or proto ID`) — pour takes a formula name or proto ID, never a path | measured |
| 17 | `bd cook <abs file> --persist` installs a proto into a repo whose own formula search paths are empty, after which `bd mol pour <name>` works there | measured |
| 18 | `bd prime` is 5715 bytes (≈1.4k tokens) | measured |
| 19 | `bd defer <id>` sets the native `❄ deferred` status; `bd list --status deferred` lists it | measured |
| 20 | A claimed (`in_progress`) step leaves `bd ready`; `bd unclaim` returns it to ready, and a `bd note` written before the unclaim survives. This is the RED fix-round loop | measured |
| 21 | Closing a **gate** bead accepts `--reason` and round-trips it: `AUDIT PASS 38 of 38` → `close_reason` | measured |
| 22 | `bd reclaim --older-than <duration>` **defaults to a 10m grace window**, and also takes `--assignee`, `--id`, `--label`/`--label-any`, `--exclude-label`, and `--any-replica` (documented unsafe unless the other replica is gone) | read from source |

### Correction to the record

Before the owner supplied <https://beads.gascity.com/workflows/formulas#formulas>
I recommended parking `bd formula`, on three grounds: `bd formula list`
returned none, the `examples/formulas/primitives/` directory the schema calls
"the verified authoring surface" does not exist locally, and `cook`/`pour`/
`wisp` were "not exposed verbs in 1.3.4." The third was false — it came from
reading a truncated `--help` listing rather than the binary (fact 2). The
first two are true but prove nothing: `bd formula list` returns none because
no formula files existed in the search paths, and it found one the moment a
file was dropped in (fact 3). **This was the session's own signature error —
absence passing for evidence — committed in my reasoning rather than in a
test.** The recommendation is withdrawn on the evidence above. Formulas are
not a nice-to-have here: facts 5, 10 and 12 make §4's gate a built-in rather
than something this kit hand-builds.

---

## 2. Section 1 — beads as the kit's record

### 2.1 One database, in pi-harness

pi-harness gets its own `.beads` (`bd init`, embedded dolt), committed to the
repo. **All harness state lives there, including lane state for lanes that
build other repositories.** A lane cutting a worktree of pdfleap records its
molecule in pi-harness's database, not pdfleap's.

Reasons, in order of weight:

1. The owner chose "its own `.beads` in pi-harness."
2. Fact 16: pour needs the formula resolvable from the database being poured
   into. One install in pi-harness beats one per target repo.
3. Harness lanes are not the target project's issues. pdfleap has 135 issues
   and its own prefix; a lane is an artifact of the harness.
4. Fact 15 makes it mechanically free: `bd -C <abs pi-harness>` works from
   any cwd.

A target repository needs no `.beads` at all. This is the one case where
fact 1 (worktree resolution) is deliberately *not* relied on: convenient
resolution from the lane's cwd would silently write harness state into
whatever database the lane happens to sit above.

Because the path crosses the hub↔builder boundary, the sub-project 2 rule
binds it: **every such path is absolute, computed by the hub, and carried in
the brief.** The brief carries one line, and builders use nothing else:

```sh
BD="bd -C /abs/path/to/pi-harness --actor <lane>"
```

### 2.2 Actor identity is not optional

`--actor` defaults to `$BEADS_ACTOR`, then git `user.name`, then `$USER`.
tmux-pane children receive only `PI_ACTORS_HOME`, `PI_ACTORS_SOCKET_DIR` and
`PATH`, and `pi-actors`' `spawn` has no `env` argument — so without
intervention **every builder is the same actor** and fact 14's ownership
check collapses into mutual sabotage. That is exactly the
`issue already claimed by builder-haiku` error from the earlier spike.

The `--actor <lane>` in the `BD` line above is therefore load-bearing, not
cosmetic. The brief template must carry it, and the composition test must
redden if it is dropped.

### 2.3 The 14 deferred rows

The two specs carry 7 deferred rows each. Two are byte-identical in both
files ("Headroom for pi"; "Whether limit-handling rewrites tier-1 pins"), and
the `maxSpawns` pair **has already drifted** — the baseline says "first
multi-lane run measured", the orchestrator says "a measured 3-lane run whose
load average and wall time leave headroom." That is one decision with two
different reopening conditions in two files: the duplicate-derivation failure
`one-fact-one-place` exists to catch, and the argument for this section.

14 rows → **11 distinct issues**, each created with:

- the condition in the description, prefixed `CONDITION: `, verbatim from
  whichever table states it (for the drifted pair, both conditions are
  recorded and the stricter one governs);
- `bd defer` (fact 19), so the native `❄ deferred` status is the parked
  state;
- a label naming its origin spec.

The markdown tables are then replaced by a pointer to `bin/parked`. A
deferral names a condition, never a plan — the `park-with-a-condition` rule
becomes mechanical, because an issue with no `CONDITION:` line is a lint
failure rather than a habit.

`bin/parked` is the port of pdfleap's `scripts/check-parked-items.mjs`
(`bun run check:parked`): it was the original ask and it becomes
`bd list --status deferred --json` plus the `CONDITION:` lint. It exits
non-zero when a deferred issue lacks a condition.

### 2.4 Rulings, provenance, memory, baselines

| Record | Verb | Replaces |
|---|---|---|
| Rulings and review findings (prose) | `bd note` / `bd comment` on the issue | the deleted `progress.md` ledger |
| Issue → commit binding | `bd provenance record --issue <id> --source <ref>` (append-only, idempotent, flags not positionals) | commit-message archaeology |
| Measured facts | `bd remember --key <k>` — injected at prime time, survives account rotation | facts stranded in spec prose |
| Baselines (assertion counts, suite totals) | `bd kv set` | numbers hard-coded in docs that drift |

The ledger loss is the specific motivation for row 1. 31 rulings were
deleted as prose when the SDD workspace was removed at the finish step; 10
survived in a handover and 284 reasoning paragraphs survive in commit bodies.
Rulings written as `bd note` on the issue they rule on cannot be deleted by a
skill's cleanup step.

### 2.5 Acceptance criteria — §1

1. `bd -C <pi-harness> count` returns ≥ 11 and `bin/parked` lists 11 deferred
   issues, each with a `CONDITION:` line.
2. `bin/parked` exits non-zero when a deferred issue's description has no
   `CONDITION:` line (asserted by mutating a fixture, not by inspection).
3. Both specs' deferred tables are replaced by a pointer, and no condition
   text exists in two places.
4. One ruling, one provenance record and one `bd remember` key exist and are
   readable via `bd recall`.

---

## 3. Section 2 — memory and `bd prime` in pi's context

`bd prime` is 5715 bytes ≈ 1.4k tokens (fact 18). The orchestrator's context
is the bottleneck, so this is a deliberate spend, and it is the whole point
of the substrate: it is how a hub that has rotated accounts or lost its
session still knows the project's measured facts.

- `bd onboard` prints the snippet it wants in an agent instructions file.
  pi-harness carries it in `policy/APPEND_SYSTEM.md`, which is already
  delivered via `--append-system-prompt`.
- Memories are injected at prime time and persist across sessions and
  account rotations — which is why the harness's measured facts (§1) belong
  in `bd remember` and not only in this document.
- The hub primes once per session, not per dispatch. Builders do **not**
  prime: they receive a brief and a `BD` line, and a builder that reads the
  project's whole memory is a builder whose context is no longer bounded.

### Acceptance criteria — §2

1. A fresh `pi` session with the kit's append-system prompt can answer a
   question whose only source is a `bd remember` key, with no file reads.
2. The hub's priming cost is asserted against a recorded `bd kv` baseline, so
   a growth in `bd prime` output is visible rather than silent.
3. A builder's brief contains no `bd prime` instruction (asserted in the
   brief template test).

---

## 4. Section 3 — lane state on beads

This retires `lib/status.sh` (the one-line status contract, `STATUS_VERDICTS`,
`status_write`/`status_parse` with their 0/2/3 and absent/malformed
distinctions) and `bin/board` (the collator).

### 4.1 The lane formula

`.beads/formulas/lane.formula.toml` in pi-harness:

```toml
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

Lanes are **poured, not wisped**: pour is the persistent phase with the audit
trail, and this kit has already paid once for discarding a record. Wisps stay
parked (§7).

Paths are stamped after pour, not interpolated into metadata — fact 6 says
metadata is not substituted, so the hub runs
`bd update <step> --set-metadata brief=<abs> --set-metadata report=<abs>`
(fact 7). The hub computes them; they are absolute; they also appear in the
brief. The database holds the pointer so a hub that lost its session can
recover it.

### 4.2 Verdicts

The hard-won contract — *a verdict is the run log's own COUNTS, with its
DENOMINATOR* — survives as the close reason, because fact 9 round-trips it
verbatim and fact 10 carries it in the pointer payload at no extra read.

| Old status line | New |
|---|---|
| `GREEN <n> of <m>` | `bd close <step> --reason "GREEN <n> of <m>"` |
| `RED <n> of <m>` | `bd note` with the report path + `bd unclaim` — the step returns to `bd ready` and is re-dispatched. This *is* the fix-round loop (fact 20) |
| `PARKED-LIMIT` | `bd note` + `bd defer <step>`. The hub reports to the owner and **does not flip accounts** — detect, park, ask, per the owner's instruction |
| `LOST` | no heartbeat. `bd reclaim --older-than <d>` reverts stale `in_progress` → ready. The supervisor passes `--older-than` **explicitly** rather than inheriting the 10m default (fact 22), and `--exclude-label parked` so a deferred lane is never reclaimed out of its parked state |
| `MISSING` / `MALFORMED` | **cease to exist.** There is no line to omit or malform; the database is the contract |

`status_write`'s validation at the write boundary does not disappear, it
moves: `close_reason` is free text, so the `^[0-9]+ of [0-9]+$` count regex
becomes a thin `bin/verdict` wrapper that refuses to close a step with a
malformed verdict. Without it, "GREEN" with no denominator is accepted by
`bd` and the contract is self-certified again.

Fact 8 is the guarantee underneath all of this: a builder cannot close a
blocked step, so it cannot report a verdict for work whose dependencies have
not landed.

### 4.3 The board

`bin/board` is replaced by three queries, none of which read work product:

- `bd ready --json` — what is dispatchable now.
- `bd mol progress <mol>` / `bd mol current <mol>` — where a lane stands.
- `bd mol ready --gated --json` — lanes whose gate has closed (§5).
- `bd mol stale` — complete-but-unclosed molecules.

**The hub must dedupe its own dispatch.** Fact 12: claiming the ready step
does not remove the molecule from `mol ready --gated`, so a hub that
dispatches on every poll double-dispatches. The filter is free because
`ready_step.status` and `ready_step.assignee` are already in the payload: the
hub dispatches only where `ready_step.status == "open"` and no assignee is
set. This is recorded as a defect in 1.3.4's help text — it promises an
exclusion it does not perform — not as a beads bug worth working around
further.

Concurrency is measured, not hoped: fact 13 ran 3 builders plus a poller
through 100 operations with zero failures. That matches the existing
"start at 3 concurrent builders" rule in `docs/HUB.md`, so no `bd serve` or
dolt-server mode is specified. Scaling past 3 stays parked (§7) — pdfleap's
2026-10-09 session, where six lanes drove a test row from 115s to 662s at
load 72.89 and a 600s watchdog killed five of six agents, is the standing
reason that number moves only on measurement.

### 4.4 Acceptance criteria — §3

1. `bd mol pour lane --var lane=<x>` creates a lane whose steps carry
   absolute brief and report paths in metadata.
2. A builder running only the brief's `BD` line can claim its step,
   heartbeat as itself, and close with a verdict.
3. A second actor cannot heartbeat or close another lane's step (fact 14,
   asserted as a negative control).
4. `bin/verdict` refuses `GREEN` without a denominator.
5. The hub's dedupe filter is asserted by a test that reddens when the
   `ready_step.status` filter is removed.
6. `lib/status.sh` and `bin/board` are deleted, and no caller references
   them.

---

## 5. Section 4 — the verify+audit gate

Sub-project 2 shipped with this gate **not implemented**, recorded in the
spec and `docs/HUB.md`, with GREEN self-certified. This section closes it,
and it is now small, because facts 5, 8, 10 and 12 make it native.

The mechanism, proven end-to-end in the rig:

1. The lane formula's `audit` step carries `gate = { type = "human",
   timeout = "24h" }`. Pour creates a gate bead that blocks the step
   (fact 5).
2. The builder closes `build`, then `verify` — in order, because fact 8
   refuses otherwise — each with a counts verdict.
3. The gate still blocks `audit`, so `bd mol ready --gated` reports nothing.
   **Measured:** with the gate open and `verify` closed, count was 0.
4. An independent auditor — not the lane's builder, enforced by fact 14 —
   closes the gate bead: `bd close <gate> --reason "<verdict>"`. The gate
   carries its own counts verdict, round-tripped verbatim (fact 21), so the
   audit's result is in the pointer payload rather than in a report the hub
   must open.
5. `bd mol ready --gated --json` now reports the molecule with its
   `closed_gate` and `ready_step`. **Measured:** count 1, with
   `ready_step.id` = the audit step.
6. The hub dispatches the audit step, applying the §4.3 dedupe filter.

The auditor's independence is the property that was missing when GREEN was
self-certified: the gate cannot be closed by the actor that did the work
without that being visible in `--actor`, and the step cannot be closed early
at all.

`timeout = "24h"` gives the gate an escalation horizon. What happens at
timeout is deliberately unspecified here and parked (§7) — there is no
measured run to size it against, and inventing an escalation policy is how
the last gate became self-certified.

### Acceptance criteria — §4

1. The full sequence above runs offline against a rig database, asserting
   count 0 before the gate closes and count 1 after.
2. The assertion reddens if the gate is removed from the formula.
3. The assertion reddens if the auditor and the builder are the same actor.
4. `docs/HUB.md`'s section stating the gate is not implemented is replaced by
   the gate's actual contract — and the replacement is asserted, because the
   previous iteration's `compose.test.sh` did not actually read
   `docs/HUB.md` (itself a parked item).

---

## 6. The composition test is a deliverable

`test/unit/compose.test.sh` (38 assertions) caught what seven scoped reviews
missed, by walking the documented procedure offline with the real binaries.
Its successor is specified here as a deliverable, not an afterthought:
`test/unit/beads.test.sh` walks

> `bd init` on a rig → pour → stamp metadata → claim → heartbeat as self →
> RED (note + unclaim) → step returns to ready → GREEN close with counts →
> gate blocks audit → `mol ready --gated` count 0 → auditor closes gate →
> count 1 → dedupe filter applied

against a `mktemp` rig database, and must redden for each of: a dropped
`--actor`, a removed gate, a missing denominator, a removed dedupe filter, a
cross-actor heartbeat, and a close attempted out of dependency order.

Hard constraints carried forward: never write under the real `~/.pi`,
`~/.claude`, `~/.beads`, or pdfleap's `.beads`; never run `install.sh`
against the real environment; do not run the live half of `test/smoke.sh`
(real subscription calls, billed).

And the rule this session paid for repeatedly: **absence passes almost every
naturally-written assertion.** Every assertion here makes a positive claim —
"this field is one of these two values" — never a stronger negative. The
`0 failures, empty stderr` result in fact 13 is only admissible because it
was paired with 25 positive `lease refreshed` lines and a negative control
that reddened.

---

## 7. Deferred, with conditions

| Deferred | Condition that reopens it |
|---|---|
| Wisps (`bd mol wisp`) for ops loops | a recurring harness loop exists whose record has no audit value — the reclaim patrol is the first candidate |
| What happens at the gate's 24h timeout | a real multi-lane run leaves a gate open past its timeout |
| `bd serve` / dolt server mode | a measured run above 3 concurrent builders shows non-zero exits against embedded dolt (fact 13 is the baseline) |
| Raising concurrency above 3 | a measured 3-lane run whose load average and wall time leave headroom (the stricter of the two drifted conditions, per §2.3) |
| `bd federation` / `sync` across machines | the harness runs on a second machine |
| `bd swarm`, `merge-slot` | two lanes need serialized conflict resolution on one file |
| Formula `expand` / `bond` composition | a second lane shape exists that shares steps with `lane` |
| `waits_for = "all-children"` fanout gates | the hub needs to block on N dynamic builders rather than a fixed step list |
| Migrating pdfleap's 135 issues or `~/.beads` | explicitly out of scope; reopens only on the owner's request |
| The 11 ported rows | each carries its own condition in its description — that is the point of §2.3 |

Everything above names a condition, not a plan.

---

## 8. What this deletes

- `lib/status.sh`, `bin/board` (§4).
- The deferred tables in both specs, replaced by a pointer to `bin/parked`.
- `docs/HUB.md`'s "gate not implemented / GREEN is self-certified" section,
  replaced by the gate contract (§5).

`bin/dispatch`, `lib/dispatch.sh`, `lib/limits.sh`, `lib/brief.sh`,
`bin/claude-for-pi`, `bin/pi-acct`, `bin/lane` and `lib/accounts.sh` are
untouched: beads has no execution primitive (fact 11), and account
resolution, the environment allowlist and the usage-limit matcher are not
state-keeping concerns.

---

## 9. Risks

1. **The record moves into a database the owner cannot read with `cat`.**
   Mitigated by `bd list`/`show`/`bin/parked` and by dolt being a git-like
   store with real history; `bd export` produces JSONL.
2. **`bd`'s help text over-promises** — facts 11 and 12 are both the tool
   describing behaviour it does not have. Every behaviour this spec depends
   on is measured in §1, and the composition test re-measures the
   load-bearing ones on every run, so a `bd` upgrade that changes them is
   caught by a red test rather than by a silently double-dispatching hub.
3. **Embedded dolt beyond 3 writers is unmeasured.** Parked with a condition
   and a baseline rather than assumed safe.
4. **One more substrate to learn.** Offset by deleting two bespoke ones
   (`status.sh`, `board`) and the markdown tables.
