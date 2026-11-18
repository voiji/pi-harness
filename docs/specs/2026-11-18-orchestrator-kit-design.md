# Pi harness — orchestrator kit design (sub-project 2 of 3)

Date: 2026-11-18. Approach C approved by owner ("the board is the interface").
Builds on sub-project 1, merged at `9b75606`: 176 assertions, shim + `pi-acct` +
per-lane account pinning working.
Baseline spec: [`2026-11-12-pi-harness-baseline-design.md`](2026-11-12-pi-harness-baseline-design.md).
Measured groundwork: [`../2026-11-12-spike-findings.md`](../2026-11-12-spike-findings.md).

## Why

[HarnessTax](https://harnesstax.github.io/) measures Claude Code at ~2× Pi's cost for
statistically indistinguishable task success, and Claude Code's mean initial context at
>10× Pi's. Sub-project 1 made Pi run on the owner's subscriptions safely. That is a
cheaper *single* agent; it is not yet leverage.

The leverage is hub-and-spoke: **control flows through the orchestrator, data does not.**
A strong model plans and judges; cheap models build in isolated worktrees; they exchange
context through files on disk rather than through the orchestrator's context window. The
orchestrator's context is the bottleneck, so it must only ever see pointers and verdicts.

## Scope

**In:** the portable lane tool, the brief/status/report contract, the board, `pi-actors`
dispatch policy, model tiering with mechanical guardrails, the verify+audit gate,
usage-limit detect-park-ask, and a derived concurrency ceiling.

**Out — sub-project 3:** wiring headroom into pi (still excluded; the baseline spec holds
the condition). **Out of scope entirely:** per-repo build setup — that lives in each
repo's own `.pi/lane-setup.sh` hook, not in this kit.

Sub-project 2 must stand alone: after it, one command dispatches N builders into N lanes
on either account, each gated, with the hub reading one line per lane.

## Facts this design rests on

### Measured, by running it

1. A `pi-actors` child **can** run a `claude-sdk/*` model — child session recorded
   `model_change {provider: "claude-sdk", modelId: "claude-haiku-4-5"}`. Builders on the
   subscription are viable. **Spawn → report was 3.6 s** for a one-write task.
2. Per-lane account routing works and discriminates: hub on `personal`, child spawned into
   a lane pinned `work`, shim observed `CLAUDE_CONFIG_DIR=…/.claude-work`.
3. `pi -p` returns when the ROOT's turn ends, while children work on — measured: root
   disconnected at 13:43:50.498, child reported at 13:43:53.467. **The parent's exit says
   nothing about the tree.**
4. `pi-verified-goal`'s usage-limit detection is a regex over error text
   (`state.ts:228`): `/usage limit|quota|rate limit|insufficient[_ ]credit|billing|429/i`.
   **It does not match the one subscription-limit error documented by name** —
   `400 Third-party apps now draw from your extra usage` contains no "429", no "quota", no
   "rate limit", and "extra usage" is not "usage limit". The recorded condition for
   adopting it required a *structured* signal; the condition did not ripen.
5. pdfleap lanes are **siblings** of the repo (`$PARENT/pdfleap-<lane>`, ~20 exist), and
   `lane.sh` writes `.lane-env` in `export VAR=value` form with a trailing
   `. $dir/scripts/git-guard.sh`. `.lane-env` is added to `info/exclude`, so git does not
   propagate it.

### Read from source, not executed

6. `spawn` takes `task, name, model, thinking, fast, fork, cwd, pane, timeout_minutes,
   resume` — **no `env` argument** (`pi-actors/src/index.ts:676-683`). Account selection
   is therefore a property of the lane, never of the spawn call.
7. tmux-pane children inherit only `PI_ACTORS_HOME`, `PI_ACTORS_SOCKET_DIR`, `PATH`
   (`broker/server.ts:171`), while headless children inherit everything
   (`runtime.ts:227`). The baseline's cwd-derived shim is immune to this by construction.
8. `fast: true` is rejected for `claude-sdk` providers. Fast mode is API-only.
9. `pi-actors` delivers each child's full final answer to its parent, **cut at 16K
   characters**. This is the mechanical threat this design exists to contain.
10. claude-sdk's `maxSessions` defaults to 3 per pi process.

### Owner's prior art, load-tested

11. pdfleap's 2026-10-09 session: six lanes each running `bun run gates` pushed the test
    row 115 s → 322 s → 662 s at load average 72.89, and **five of six agents were killed
    by `Agent stalled: no progress 600s`** while correctly waiting on their own gate run.
    The derived rule — *lanes do not run the global gate; the controller does* — is
    adopted here verbatim.
12. pdfleap's lane-rules define a verdict as **"the run log's own COUNTS, with its
    DENOMINATOR — never an exit code, never a notification."** Adopted, with one
    amendment earned in sub-project 1 (see Risks).

## Architecture

### 1. Three artifacts, one writer each

| Artifact | Writer | Reader | Size |
|---|---|---|---|
| `lanes/<lane>.brief.md` | hub | that builder | ~20 lines |
| `lanes/<lane>.status` | that builder | hub, collated | **one line** |
| `docs/lanes/<date>-<lane>-report.md` | that builder | hub only when red | unbounded |

**One writer per file, always.** Six builders appending to a shared board is a write race
that produces torn rows reading as corruption; pdfleap avoids it only because a human
curates the board after lanes finish, which an orchestrator cannot. So lanes never share a
writable path, and the hub **collates** the board on demand from the per-lane status files.

The status line is the hub's entire view of a lane:

```
<lane> <VERDICT> <counts-with-denominator> <report-path> <model> <account>
auth   GREEN     43 of 43                  docs/lanes/2026-11-18-auth-report.md  sonnet-5-5  work
```

A builder's pushed final answer to the hub is **that line and nothing else**. Fact 9 means
a verbose builder would otherwise cost the hub 16K; this contract makes it cost one row.

### 2. The brief

Ported near-verbatim from the owner's `docs/lanes/2026-10-10-lane-rules.md`, which already
encodes the expensive lessons. Required fields:

- **Objective** — one sentence.
- **Tier** — `mechanical` / `feature` / `tracer`; drives the model (§3).
- **Files in scope** — explicit paths. This bounds the lane and is what makes a lane's
  diff reviewable.
- **Verify command** — exact, runnable, fast. Output goes to a file.
- **Report path** — where the narrative goes.
- **Done means** — the verify command's counts with denominators, plus auditor approval.
- **What NOT to run** — the global gate, explicitly. Fact 11.
- **Account** — recorded for the audit trail; the lane's `.lane-env` is what actually
  decides (fact 6).

Report shape, also the owner's: **seam surprises first**, what was measured with numbers,
what changed, verdicts verbatim with denominators, what was left undone and why.

### 3. Model tiering — the hub decides, the guardrails are mechanical

| Lane shape | Model |
|---|---|
| mechanical, single file | `claude-haiku-5-5` |
| feature, multi-file | `claude-sonnet-5-5` |
| ambiguous or cross-cutting | **the hub plans it itself and does not spawn** |

Three constraints the dispatcher **enforces** rather than requests:

- **The auditor's model ≠ the builder's model.** A model auditing its own work is the main
  way a green goes unearned.
- **Escalation is a one-way ratchet with a recorded reason.** A lane that fails on Haiku
  may be re-spawned on Sonnet; the brief records why. That is the audit trail for "why did
  this run cost what it did".
- **No builder on Fable or Opus** without an explicit note in the brief.

`fast: true` is never passed to a claude-sdk builder (fact 8).

### 4. The gate

```
builder calls goal_complete
  ├─ 1. verify   exact command from the brief; must exit 0; output captured to a file
  ├─ 2. audit    fresh pi, no history, read-only tools, model ≠ builder's,
  │              reads brief + diff + verify output, must end `VERDICT: APPROVED`
  └─ 3. hub      reads the status line only
3 rejections  → the lane blocks for the owner
```

> **NOT IMPLEMENTED (2026-11-18).** None of the gate above exists in the
> shipped kit. There is no verify step, no auditor, and no rejection
> counter: nothing reads the brief's `Verify` field, and
> `dispatch_audit_model` -- the auditor-selection primitive -- has no
> production callers. **Builders self-certify**, so a `GREEN` row on the
> board means *the builder said GREEN*, not that its verify command ran or
> that an independent auditor approved the work. Success criteria 2 and 3
> below are unmet and deferred; the condition that reopens them is in the
> deferred table. `docs/HUB.md` carries the same statement where the hub
> will read it. Everything else in this section is design intent, retained
> because the gate is still the intended shape -- not a description of
> current behaviour.

**Formatting is not in verify.** It runs once, at the hub, before merge. This is the
owner's "no endless loops of formatting before it's necessary", made structural rather
than aspirational.

### 5. Usage-limit handling — detect, park, ask

Fact 4 means the kit cannot inherit a usable detector, so it owns one. Two triggers:

- an error matching the kit's own matcher, which **must** include the
  `Third-party apps now draw from your extra usage` shape alongside the conventional
  `429` / `quota` / `rate limit` forms;
- **two consecutive generic provider errors on the same lane** — a backstop for a limit
  phrased in a way no matcher anticipated.

On either: the lane parks with state intact, its status line reads
`PARKED-LIMIT <account>`, and the hub reports which account is exhausted. The flip stays
one owner command (`pi-acct set <other>`); the kit never switches accounts on its own.

**Pinned lanes do not move.** A tier-1 `.lane-env` pin beats the pointer by design, so
switching accounts for pinned lanes means editing those pins. Whether limit-handling
should rewrite pins is deferred below.

### 6. Concurrency, derived not chosen

Start at `maxSpawns: 3`. One builder = one pi process = at least one `claude` process, and
claude-sdk's `maxSessions` defaults to 3 per pi process (fact 10). Measure a real
multi-lane run — wall time, load average, and whether any lane approaches the 600 s
no-progress watchdog — then raise deliberately. Fact 11 is what a wrong ceiling costs.

### 7. What the hub never does

- **Never `pi -p`.** Fact 3: the parent's exit is a lie about the tree.
- **Never reads a report file** unless that lane's verdict is red.
- **Never runs a builder's work itself**, and never runs the global gate concurrently with
  live lanes.

## Error handling

- **A lane's verify fails:** the output tail returns to the builder, the goal stays active,
  the status line reads `RED <counts>`. Not an escalation.
- **A builder crashes, times out or is lost:** `pi-actors` delivers one end notice with a
  reason; the hub writes `LOST <reason>` into the board rather than inferring success.
- **A status file is missing when the hub collates:** the board shows a **missing row**,
  never a green one. Absence is reported, never interpreted.
- **An auditor crashes or emits no verdict:** the goal pauses. It never loops.
- **Three audit rejections:** the lane blocks for the owner, with the findings.

## Testing

Offline, hermetic, gating every change:

1. Brief/status/report round-trip against fixture files — a status line that is missing,
   malformed, or lacking a denominator must be rejected, not defaulted.
2. The board collator over N fixture status files, including a missing one and a torn one.
3. Lane creation: worktree + `.lane-env` + account pin; the hook runs when present and is
   skipped cleanly when absent; `lane rm` refuses a dirty lane.
4. `.lane-env` written by the kit is parseable by the baseline's `lane_pin_parse` — the two
   halves must agree on the grammar.
5. The limit matcher against a corpus of real error strings, **including the
   `Third-party apps now draw from your extra usage` text**, and including strings that
   must NOT match.
6. The dispatcher refuses an auditor model equal to the builder's.

Live, with a real tree: one two-lane dispatch on both accounts, verifying the gate fires,
the board collates, and the hub's context grows by rows rather than reports.

**Every assertion must be shown red.** Sub-project 1 shipped ten assertions that were green
and measured nothing, every one caught only by mutation. A green whose red state has not
been observed is not evidence, and `N of N` is not sufficient on its own.

## Risks

- **The 16K push is the main threat and the contract is the only guard.** `pi-actors` has
  no hook to truncate a child's report, and patching a Quint-verified delivery protocol is
  a worse trade than enforcing a contract. So the brief caps the pushed answer, the auditor
  rejects a non-conforming report, and the hub's standing instruction is to act on the
  board. Measure the hub's context growth on the first real run; if a builder blows it
  anyway, that is the signal to revisit, with data.
- **Counts are not a sufficient verdict.** The owner's rule — counts with a denominator,
  never an exit code — was necessary and not sufficient: sub-project 1 produced
  `10 of 10`, `12/12`, `14/14` and `16/16` while a guard under test was provably inert.
  The amended rule: a verdict is counts with a denominator **over assertions whose red
  state has been observed**.
- **A board the hub trusts can be stale.** A builder that dies after writing `GREEN` but
  before its report leaves a green row and no narrative. The collator must cross-check that
  the named report path exists, and report a mismatch rather than the row.
- **Grade findings on first-contact probability, not subtlety.** Sub-project 1's only
  finding that broke on first use in a real terminal was graded *Minor* (`pi-acct` not on
  `PATH`), below two fail-closed Criticals that each needed a malformed config to surface.

## Deferred, each with a condition

| Deferred | Condition that reopens it |
|---|---|
| Headroom for pi | a measured pi session where >25% of input tokens are tool results over 2000 tokens |
| Mechanical truncation of the 16K push | a measured run where a builder's pushed answer exceeds the brief's cap despite the contract |
| Whether limit-handling rewrites tier-1 pins | the first multi-lane run in which a pinned lane hits a limit |
| Raising `maxSpawns` above 3 | a measured 3-lane run whose load average and wall time leave headroom |
| `pane: true` builders (herdr/tmux) | the owner wants to watch a lane live; note fact 7 — panes lose `CLAUDE_CONFIG_DIR`, and only the cwd-derived shim makes that safe |
| Per-repo lane setup beyond the hook | a second repo needs something the hook cannot express |
| **The verify+audit gate of §4** (success criteria 2 and 3) | the end-to-end loop runs -- a hub dispatching real builders into real lanes and reading their rows -- and the owner wants verdicts they did not have to trust. Until the loop runs there is nothing for a gate to gate; once it does, self-certified greens are the next thing in the way. |

## Success criteria

1. One command dispatches two builders into two lanes on two different accounts, each
   lane's account confirmed by the shim's resolved directory.
2. A builder whose verify fails cannot reach `VERDICT: APPROVED`.
   **UNMET, DEFERRED** -- the gate is not implemented; see the note at §4 and the
   deferred table. No mechanism in the kit could produce or block `VERDICT: APPROVED`.
3. A builder whose work does not match its brief is rejected by an auditor on a different
   model, with the finding readable.
   **UNMET, DEFERRED** -- the gate is not implemented; see the note at §4 and the
   deferred table. No mechanism in the kit could produce or block `VERDICT: APPROVED`.
4. The hub's context grows by one row per lane, not one report per lane — measured, by
   comparing the hub's transcript size against the sum of the report files.
5. A lane that hits a usage limit parks with state intact and names the exhausted account;
   the owner's one-command flip resumes it.
6. The board shows a **missing row** for a builder that never wrote its status, and a
   mismatch for one whose named report does not exist.
7. The offline suite gates every change, and every assertion in it has been observed red.
