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
| 14 | Only the **assignee** may heartbeat: `bd --actor b1 heartbeat <b2's issue>` → `issue already claimed by b2`, exit 1. Refined by fact 23 — the constraint is assignee, not claimant | measured (negative control) |
| 15 | `bd -C <abs path>` works from an unrelated cwd: `bd -C <rig> count` → 15, `bd -C <rig> ready --json` → 1 issue | measured |
| 16 | `bd mol pour <absolute file path>` is **refused** (`not found as formula or proto ID`) — pour takes a formula name or proto ID, never a path | measured |
| 17 | `bd cook <abs file> --persist` installs a proto into a repo whose own formula search paths are empty, after which `bd mol pour <name>` works there | measured |
| 18 | `bd prime` is 5715 bytes (≈1.4k tokens) | measured |
| 19 | `bd defer <id>` sets the native `❄ deferred` status; `bd list --status deferred` lists it | measured |
| 20 | A claimed (`in_progress`) step leaves `bd ready`; `bd unclaim` returns it to ready, and a `bd note` written before the unclaim survives. This is the RED fix-round loop | measured |
| 21 | Closing a **gate** bead accepts `--reason` and round-trips it: `AUDIT PASS 38 of 38` → `close_reason` | measured |
| 22 | `bd reclaim --older-than <duration>` **defaults to a 10m grace window**, and also takes `--assignee`, `--id`, `--label`/`--label-any`, `--exclude-label`, and `--any-replica` (documented unsafe unless the other replica is gone) | read from source |
| 23 | **Ownership is by assignee, not by the actor that claimed.** `bd --actor hub update X --status in_progress --assignee lane1` succeeds, then `bd --actor lane1 heartbeat X` succeeds, while `bd --actor lane2 heartbeat X` fails with `already claimed by lane1`. The hub can claim *on behalf of* a builder | measured (with negative control) |
| 24 | **The lease TTL is 300s.** A heartbeat at epoch `T` set `lease_expires_at` to `T + 300` exactly | measured |
| 25 | `bd export` emits JSONL (one `{"_type":"issue",…}` per line) — a git-committable record. `bd hooks install` provides chained `pre-commit`, `post-merge`, `pre-push`, `post-checkout` and `prepare-commit-msg` (agent identity trailers) | measured / read from source |
| 26 | `.beads/.gitignore` excludes `embeddeddolt/`, `dolt/`, `ephemeral.sqlite3*` (wisps), `backup/` and every runtime lock; `metadata.json` and `config.yaml` are tracked by default. **Issue data is therefore not in git** | measured |
| 27 | A formula's `phase = "liquid"` key parses and `bd formula show` renders the formula with its 3 steps and dependency arrows | measured |
| 28 | **`bd mol pour --json` returns `id_mapping`, keyed by formula step id** — `{"lane": "<root>", "lane.build": …, "lane.verify": …, "lane.audit": …, "lane.gate-audit": "<the gate bead>"}` — plus `new_epic_id` and `schema_version: 1`. Every step and the gate are addressable without matching titles | measured |
| 29 | `bd init` takes ~5s (dolt). One rig per suite run, not one per assertion | measured |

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

pi-harness gets its own `.beads` (`bd init`, embedded dolt). **All harness
state lives there, including lane state for lanes that build other
repositories.** A lane cutting a worktree of pdfleap records its molecule in
pi-harness's database, not pdfleap's.

**What is and is not in git.** `bd init`'s own `.gitignore` excludes
`embeddeddolt/`, so the issue *data* is not committed; `metadata.json`,
`config.yaml` and `.beads/formulas/` are (fact 26). This cuts against the
motivation in §0: the 14 markdown rows this spec deletes *were* in git
history, and moving them into dolt makes the record less durable unless
something replaces that. So one thing does:

- `bd export` emits git-committable JSONL (fact 25). A `pre-commit` hook
  from `bd hooks install` writes `.beads/export.jsonl`, and that file is
  committed. The record then lives in git history exactly as the markdown
  tables did, while remaining queryable in dolt.
- This is a hard requirement of §1, not a nicety. Until the export is
  committed, beads is a *less* durable home for the record than the
  markdown it replaces, and the ledger loss of §2.4 is a standing
  demonstration of what that costs.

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

### 2.3 The deferred rows: 14 in tables, 4 orphaned

The two specs carry 7 deferred rows each. Two are byte-identical in both
files ("Headroom for pi"; "Whether limit-handling rewrites tier-1 pins"), and
the `maxSpawns` pair **has already drifted** — the baseline says "first
multi-lane run measured", the orchestrator says "a measured 3-lane run whose
load average and wall time leave headroom." That is one decision with two
different reopening conditions in two files: the duplicate-derivation failure
`one-fact-one-place` exists to catch, and the argument for this section.

**Four more items exist nowhere on disk.** The residual findings from
sub-project 2's final review — `compose.test.sh` not actually reading
`docs/HUB.md`; `bin/board` keying rows by field 1 while `--expect` keys by
filename; `test/lib/env.sh`'s tmp-dir leak coverage; `lane pin` eating a
trailing comment and its duplicate-`LANE_ACCOUNT` behaviour — were parked in
the SDD ledger that was deleted. A search of `docs/`, `test/` and
`git log --grep` finds no parked record of any of them. They survive only in
this session's handover, which is the loss of §2.4 happening a second time
while this spec is being written. They are therefore in scope.

(The third may be partly addressed already: `test/smoke.sh` item 11 asserts
a suite leaks no `python3` wrapdir, and its header says the leak was fixed.
The residual was about `env.sh`'s *coverage* specifically. That ambiguity
goes in the issue's condition rather than being resolved by guesswork here.)

14 table rows + 4 residuals → **15 distinct issues**, each created with:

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

1. `bd -C <pi-harness> count` returns ≥ 15 and `bin/parked` lists 15 deferred
   issues, each with a `CONDITION:` line.
2. `bin/parked` exits non-zero when a deferred issue's description has no
   `CONDITION:` line (asserted by mutating a fixture, not by inspection).
3. Both specs' deferred tables are replaced by a pointer, and no condition
   text exists in two places.
4. One ruling, one provenance record and one `bd remember` key exist and are
   readable via `bd recall`.
5. `.beads/export.jsonl` is committed and a `pre-commit` hook refreshes it;
   asserted by mutating an issue and checking the export changes (fact 25).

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

1. **Offline:** the composed append-system payload provably carries the
   `bd prime` output, asserted by matching a `bd remember` key's text in the
   composed prompt. The live variant -- a fresh `pi` session answering from
   that key alone -- is a billed subscription call and belongs in the live
   half of `test/smoke.sh`, which is not run here.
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
| `LOST` | the lease expired. `bd reclaim --older-than <d> --exclude-label parked` reverts stale `in_progress` → ready. The supervisor passes `--older-than` **explicitly** rather than inheriting the 10m default (fact 22), and excludes parked lanes so a deferred lane is never reclaimed out of its parked state |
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

**The hub claims at dispatch, before spawning.** Fact 12 says claiming the
ready step does not remove the molecule from `mol ready --gated`, so the hub
must filter on `ready_step.status`/`ready_step.assignee`, which are already
in the payload and cost no extra read. But filtering alone does not close the
race: if the *builder* claims, then between spawn and that claim sit pi
startup, `claude` startup and the model reading its brief — tens of seconds
during which the hub keeps polling and re-dispatching the same step. The same
race applies to plain `bd ready` on first dispatch.

So the claim moves one step earlier, and fact 23 is what makes it possible:
ownership is by assignee, not by claimant. `bin/dispatch` runs

```sh
bd -C <abs pi-harness> --actor hub update <step> --status in_progress --assignee <lane>
```

*before* spawning, and the builder — running as `--actor <lane>` — can still
heartbeat and close the step it was assigned. A step that is already
`in_progress` with an assignee is never dispatched again. This is the
sub-project 2 rule ("the hub computes, the brief carries") applied to
ownership rather than to paths.

### 4.3.1 Heartbeats are a dispatcher concern, not a model's

The lease TTL is 300s (fact 24) and a builder is a language model: it
heartbeats only when it chooses to run the command, and it will not do so
during a ten-minute `bun test`. A TTL of 300s against a silent step that
long means `LOST` fires on healthy work — the failure mode that killed five
of six pdfleap agents in a different costume.

Therefore the heartbeat is **owned by the kit, not by the builder's
prompt**: a sidecar refreshes the lease every 120s (well inside the 300s
TTL) and the builder's brief contains no heartbeat instruction at all.

**Whose process, though.** `bin/dispatch` only *prints* spawn arguments — the
hub performs the `spawn` — so there is no builder process the kit can see,
and "tied to the process lifetime" is not implementable as stated. The
sidecar is therefore a **hub-driven timer bounded by state**: `bin/heartbeat
start <issue> <actor>` at dispatch, `bin/heartbeat stop <issue>` when the
hub sees the report, and the sidecar exits on its own when either

- the issue leaves `in_progress` (closed, unclaimed or deferred — including
  by another actor), so an orphaned sidecar cannot keep a dead builder's
  lease alive; or
- `PI_HARNESS_HEARTBEAT_MAX` (default 3600s) elapses, which is the same
  watchdog reflex that pdfleap's 600s timeout encodes.

**The claim and the spawn are not atomic.** The hub claims before spawning
(§4.3), so a `spawn` that fails afterwards leaves a step `in_progress` with
no builder — and an LLM hub cannot be relied on to observe its own tool
failure. Two things make that state visible rather than silently healthy:
the sidecar heartbeats **once immediately**, before its first sleep, so a
step whose spawn never happened has a lease that never advances; and
`bin/lanes ready` reports a claimed step whose lease has expired as `STALE`
rather than folding it in with healthy work. `bd reclaim --older-than` then
returns it to ready without the hub having to notice.

`LOST` keeps a precise meaning: **nothing is refreshing the lease.** Under
the alternative — a model remembering to heartbeat — it would have meant
"the model was busy or forgot", indistinguishable from progress and
therefore worthless as a signal.

### 4.3.2 The RED loop has a breaker

RED → note → unclaim → ready → re-dispatch (§4.2) is a loop, and the owner's
brief says "no endless loops." It is bounded the way the SDD process that
built this repo bounds it — five rounds, with model escalation at round 4 —
and the counter lives where the hub already writes: the hub stamps
`bd update <step> --set-metadata round=<n>` at dispatch, in the same call
that claims the step (§4.3), so the count cannot drift from the dispatch
that caused it.

| Round | Action |
|---|---|
| 1–3 | re-dispatch the same builder tier |
| 4–5 | re-dispatch one tier up (the escalation the orchestrator's tiering table already defines) |
| at 5 | stop. `bd note` the final verdict, `bd defer` the step, and report to the owner |

At the cap the lane parks rather than burning the account — which is the same
disposition as `PARKED-LIMIT`, and for the same reason: the owner asked to be
asked.

**Who writes `PARKED-LIMIT`.** Not the builder: when a usage limit hits, the
builder is the thing that failed, and a process that cannot talk to the API
cannot be relied on to write its own epitaph. `bin/dispatch` owns it — it
already matches limit text through `lib/limits.sh`, so it writes the note and
the `bd defer`, exactly as it owns the heartbeat sidecar for the symmetric
reason (§4.3.1). The builder's brief asks it to do neither.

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
2. The hub claims and assigns a step before spawning, and a builder running
   only the brief's `BD` line can close the step it was assigned (fact 23).
3. A step already `in_progress` with an assignee is never dispatched twice —
   asserted by polling twice without the builder having acted, which is the
   window the race actually opens in.
4. The heartbeat sidecar refreshes a lease across an interval longer than
   300s (fact 24) with no builder action, and stops when the process exits.
5. A step re-dispatched after RED carries an incremented `round`, and at
   round 5 the lane is deferred rather than re-dispatched.
6. A third actor cannot heartbeat or close another lane's step (fact 14,
   asserted as a negative control).
7. `bin/verdict` refuses `GREEN` without a denominator.
8. The dedupe filter is asserted by a test that reddens when the
   `ready_step.status` filter is removed.
9. `lib/status.sh` and `bin/board` are deleted, and no caller references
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
   `docs/HUB.md` — one of the four residuals now brought into scope (§2.3).

---

## 6. The composition test is a deliverable

`test/unit/compose.test.sh` (38 assertions) caught what seven scoped reviews
missed, by walking the documented procedure offline with the real binaries.
Its successor is specified here as a deliverable, not an afterthought:
`test/unit/beads.test.sh` walks

> `bd init` on a rig → pour → stamp metadata → **hub claims and assigns** →
> sidecar refreshes the lease past 300s →
> RED (note + unclaim) → step returns to ready → GREEN close with counts →
> gate blocks audit → `mol ready --gated` count 0 → auditor closes gate →
> count 1 → dedupe filter applied

against a `mktemp` rig database, and must redden for each of: a dropped
`--actor`, a removed gate, a missing denominator, a removed dedupe filter, a
cross-actor heartbeat, a close attempted out of dependency order, a claim
that happens after the spawn instead of before it, and a round counter that
does not stop at 5.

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
| The 15 ported rows | each carries its own condition in its description — that is the point of §2.3 |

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
2. **`bd`'s help text over-promises** — fact 11 is the tool naming a verb it
   does not ship, and fact 12 is a promised exclusion that `--assignee` does
   not satisfy. Whatever "hooked" means in 1.3.4, assigning the step is not
   it; the spec does not claim the mechanism is absent, only that it cannot
   be relied on for dedupe. Every behaviour this spec depends
   on is measured in §1, and the composition test re-measures the
   load-bearing ones on every run, so a `bd` upgrade that changes them is
   caught by a red test rather than by a silently double-dispatching hub.
3. **Embedded dolt beyond 3 writers is unmeasured.** Parked with a condition
   and a baseline rather than assumed safe.
4. **The record leaves git unless the export is committed** (fact 26). This
   is the one way this design could be *worse* than the markdown it
   replaces, so §2.1 makes the JSONL export a requirement rather than an
   optional nicety, and §1's criterion 5 asserts it.
5. **One more substrate to learn.** Offset by deleting two bespoke ones
   (`status.sh`, `board`) and the markdown tables.
