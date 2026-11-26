# Workspace — design (sub-project 6): one registry, one controller, many projects

Date: 2026-11-24. Status: draft for owner review, **revision 2**. Nothing in
it is built. Builds on sub-projects 1, 2, 4 and 5 (README). Research record:
the 2026-11-24 session that read beads, Gas City, Delta and the wider field;
sources are listed at the end, and every vendor claim below is marked as
**read, not executed**.

Revision 2 answers
[`docs/reviews/2026-11-24-workspace-design-review.md`](../reviews/2026-11-24-workspace-design-review.md).
The changes are listed in §14. Six of them were design choices made in
review; the owner accepted all six on 2026-11-24 (§0.1).

## 0. What changes, in one paragraph

Today the kit orchestrates lanes inside one orchestrated repo, for as long
as a hub session is open. This sub-project adds the two things that are
missing for a workspace that runs while the owner is away: a **registry**
(what projects exist, what stage each is in, how healthy each is) and a
**controller** (a deterministic loop that dispatches, lands, parks, pauses
and wakes the orchestrator). The orchestrator stays a model and stays thin:
it prepares lanes and judges failures; it no longer dispatches. The
execution runtime under the controller is deliberately **not chosen here**:
§5 is a spike that chooses it by measurement.

### 0.1 Owner rulings, accepted 2026-11-24

1. **Threat model.** This revision assumes a *cooperating builder that
   improvises past its brief*, as `docs/HUB.md` does. §4.5 is written for
   that and says what it does not cover. The alternative, an untrusted
   builder, needs OS-level isolation and is a separate sub-project (§10).
2. **The shadow log is demoted** from an enforcement to a diagnostic
   (§4.5), because the controller-run gate already removes what a transient
   edit could gain.
3. **Two formulas.** `lane` gains a `land` step; `lane-poc` is the same
   without the audit gate (§4.3). The first revision required the formula
   to stay unedited.
4. **`workspace.tsv`, not `workspace.toml`** (§4.2), to match the kit's
   other four tables and stay parseable in plain shell.
5. **A lane that touches a protected path always lands through a human
   gate**, at every stage (§4.5).
6. **One brief per dispatched step**, not one per lane. The template's
   `Issue:` field names a step; `docs/HUB.md`'s "one brief per lane" is
   corrected with the rest of that file (§12).

## 1. Why

`repo-gates`' `LANES.md` states the limit in the owner's words: "a lane is a
worktree plus a series of dispatches, not a daemon. There is no per-lane
loop unless one is scheduled deliberately." `docs/HUB.md` step 6 is "End
your turn" -- the scheduler is the hub's own turn boundary. That is correct
for attended work and it is the whole reason nothing happens overnight.

Three owner rulings from 2026-11-24 fix the shape:

1. The value of `bd`'s formulas and gates is that they are **not text
   strings in markdown**: a blocked step is refused, not discouraged. The
   requirement is enforced structure, not a specific CLI.
2. Agents must run **while the owner is away**.
3. The registry is read by **both** the owner and the orchestrator.

One rule follows from (1) and governs every section: **anything the
orchestrator would have to remember becomes a refusal by a tool.**

## 2. Scope

**In:** the project registry and its collectors; stage as a policy
selector; the split of today's dispatching into *prepare* (model) and
*dispatch* (controller); the controller loop; landing; pause at three
scopes; unattended usage-limit handling; what an unattended builder's claim
is worth; the runtime seam; the spike that picks a runtime.

**Out, each with a condition in §10:** a web dashboard, analytics and
telemetry collectors, Delta, holdout scenarios, replacing `bd`, isolation
against an untrusted builder.

**Out entirely:** per-repo build setup (still each repo's
`.pi/lane-setup.sh`), anything multi-user, anything multi-machine.

## 3. Facts this design rests on

### 3.1 Read in this repo, 2026-11-24

1. `.beads/metadata.json`: `dolt_mode: embedded`; `.beads/.local_version`:
   `1.3.4`.
2. The kit holds **one** database for every orchestrated repo: every `bd`
   call carries `-C <absolute kit root>` (`docs/HUB.md`).
3. Beads-record spec, risk 3: "Embedded dolt beyond 3 writers is
   unmeasured." Still true. `docs/HUB.md` caps the hub at **3 concurrent
   builders in total**, measured clean against the embedded database.
   *Raised to 6 on 2026-11-25 (ph-mzz).*
4. `docs/HUB.md`: the audit gate "is not a security boundary" -- an actor
   with direct `bd` or shell access can forge it, and "none of it can"
   hold against such an actor.
5. Kit spec fact 10: claude-sdk's `maxSessions` defaults to 3 **per pi
   process**, not per account. Kit spec fact 3: `pi -p` returns when the
   root's turn ends, while children work on.
6. Kit spec fact 11: six lanes each running the global gate took the test
   row 115 s -> 662 s and killed five of six agents. Lanes do not run the
   global gate; the controller does.
7. `bin/dispatch` validates the brief, claims the step, stamps the round,
   starts the lease and **prints** five fields. It does not spawn. Around
   it, `docs/HUB.md` has the hub model run `bin/lane new`, `bd mol pour`,
   the metadata stamp, the `spawn` tool call, `bin/heartbeat stop`,
   `bin/lanes audit-assign` and the auditor's dispatch.
8. `spawn` is a `pi-actors` tool called by a model. No non-model entry
   point is known (U7).
9. `beads_dispatchable` (`lib/beads.sh`) returns `<id>\t<title>` from the
   one database. The `lane` formula has one variable, `lane`. **No bead,
   lane or brief carries a project.**
10. The lease is held by a sidecar (`bin/heartbeat`) bounded by the issue's
    state and by `HEARTBEAT_MAX` = 3600 s, not by the builder process. A
    killed builder keeps a live lease for up to an hour; a healthy step
    longer than an hour loses it.
11. `lib/limits.sh` defines `limit_match` and `limit_should_park`. **Neither
    has a caller** in `bin/`, `lib/` or `extensions/`. `PARKED-LIMIT` is
    written by whoever runs `bin/verdict`. `LIMIT_RE` includes
    `overloaded_error` and `draw from your extra usage`.
12. `spawn-tiers.tsv`: `review` is an `adhoc` row, not a lane tier.
    Auditors are routed by `dispatch_audit_model` at `thinking: high`.
13. `~/.claude/hooks/wip-snapshot.py` (read, 96 lines; wired by
    `policy/cc-hooks.tsv` on `PostToolUse edit|write`, scope `child`):
    commits **the one path named in the tool input** to
    `refs/wip/<agent>` through a private index; writes nothing when the
    tree is unchanged; exits 0 on every error; runs inside the builder's
    own session. An edit made through `bash` produces no snapshot.
14. A lane worktree shares the main checkout's git directory. Nothing in
    the kit refuses a ref update to the default branch from a lane.

### 3.2 Read from vendor docs and third-party write-ups, not executed

15. Gas City: a controller reconciles declared agents against running
    sessions each tick, sizes pools between `min_active_sessions` and
    `max_active_sessions`, and reads progress from the bead store and event
    bus rather than calling agents back. On restart it adopts live sessions.
16. Gas City orders pair a trigger (cooldown, cron, condition, event,
    manual) with a formula; **exec orders run shell with no agent**.
17. Gas City commands: `gc suspend` / `gc resume`, `gc rig suspend|resume`,
    `gc agent suspend|resume`, `gc runtime drain`. A supervisor API listens
    on `127.0.0.1:8372`; `gc dashboard` reads it.
18. Gas City 1.5.1's harness recipes list `pi` as a built-in,
    login-based provider (superseded by the Stage B measurement in §5).
    Runtime providers: tmux, subprocess, exec, ACP,
    Kubernetes, herdr.
19. Every (2026-06): Gas City "not yet ready for prime time"; setup took a
    room of engineers a day; every task starts a fresh session.
20. `bd` embedded mode holds an exclusive, **non-blocking** file lock for
    the life of each command (Beadbox's source review of 1.0.0). A second
    caller fails at once. `beads_as` does not retry.
21. herdr: a background server keeps agent terminals alive, reports
    working / blocked / idle, exposes a socket API, and ships a pi
    integration.
22. Delta: records every edit between commits with an author (person or
    agent), but enforces no check, exposes no documented query over deltas,
    and stores repository contents on its own servers. Its roadmap has a Pi
    plugin in progress and nothing on verification.

### 3.3 Unmeasured

- **U1** *Answered by Stage B: yes (§5).*
- **U2** Does per-lane account pinning survive a runtime-launched session?
- **U3** Does gc run the kit's `lane` formula against the kit's one
  database (fact 2), or does it insist on a store per rig?
- **U4** *Answered by Stage A in both modes: yes (§5).*
- **U5** What does an idle controller cost in model turns? The target is 0.
- **U6** *Answered by reading; now fact 13.*
- **U7** Does `pi-actors` have any entry point for `spawn` and `send` that
  is not a model's tool call?
- **U8** Can a shell process deliver a message into a live pi session
  through the candidate runtime?
- **U9** Can the runtime hand the controller a session's **API error
  object**, as `lib/limits.sh`'s input contract requires?
- **U10** Does a `reference-transaction` hook in the shared git directory
  fire for a ref update made from a lane worktree?

## 4. Architecture

### 4.1 Three layers and one boundary

| Layer | Nature | Reads | Writes |
|---|---|---|---|
| Registry | deterministic collectors | git, gates, `bd`, CI | one JSON file per (project, collector) |
| Controller | deterministic tick | `bd`, the runtime, pause flags, registry | dispatches, gate results, merges, parks, wake messages |
| Judgement | models: orchestrator, builders, auditors | briefs, pointers | plans, briefs, code, **claims** |

The boundary: **a model's output is a claim; only a controller-run check
is a result.**

Three vocabularies, never mixed:

| Who says it | Words |
|---|---|
| Builder or auditor, through `bin/verdict` / `bin/lanes audit` | `GREEN`, `RED`, `PARKED-LIMIT`, `LOST` |
| Controller, after running the gate itself | `PASS`, `FAIL` |
| Registry, about a project | `HEALTHY`, `DEGRADED`, `FAILING`, `UNKNOWN` |

### 4.2 The registry

**Declared state** is owner-written and versioned: `workspace.tsv`.

```
# name	path	stage	account	audit_account	share
pdfleap	/abs/path/pdfleap	mvp	personal	work	2
```

`path` is absolute, per the one path rule. `stage` is `poc | mvp |
production`. `audit_account` may be `-`. A workspace-wide `max_builders`
row sets the total ceiling; it starts at 6 (owner ruling 2026-11-25, ph-mzz; fact 3 said 3). A model never edits
this file. Promotion between stages is the owner's act.

**The project key (fact 9).** Preparation (§4.4.1) stamps
`project=<name>` as metadata on every step of a lane's molecule.
`bin/lanes ready`, `stale` and `gated` gain a project column read from it.
A step with no `project`, or one naming a project absent from
`workspace.tsv`, is never dispatched and is listed by `bin/lanes
unprepared`.

**Observed state** is collector-written:
`registry/<project>/<collector>.json`, written atomically (temp + rename).

```json
{"schema": 1, "collector": "git", "collected_at": "<iso8601>",
 "source": "<command line that produced it>", "ok": true, "facts": {}}
```

One writer per file, always. `bin/projects` collates on demand and
**refuses** a file that fails its schema; a refused file reads as
`UNKNOWN`, never as its last good value.

Collectors, all plain shell, none of them a model:

| Collector | Facts |
|---|---|
| `git` | last-commit age, dirty, ahead/behind, commits in 7 d, open lane branches, default-branch head |
| `gates` | stamp present, stamp names `HEAD`, last run's counts with denominator, BYPASS/skip rows |
| `beads` | per project: ready, in progress, stale, gated (`bin/lanes`), parked (`bin/parked`) |
| `ci` | last run on the default branch: conclusion, age |
| `sessions` | live lanes and the account each holds -- **for display only** |

The registry is a view for the owner and the orchestrator. The controller
does **not** decide capacity or dispatch from it: those read `bd` and the
runtime live (§4.4), because a cached fact is the wrong input to a claim.

**Health is derived, not stored.** One function, first match wins:

| Health | When |
|---|---|
| `UNKNOWN` | any collector the stage requires is missing, refused, `ok: false`, or older than its TTL |
| `FAILING` | the last gate run at `HEAD` has a failure; or CI's last default-branch run failed; or the default-branch head is not one the controller landed or the owner acknowledged (§4.5) |
| `DEGRADED` | the gate stamp does not name `HEAD`; or the main checkout is dirty; or a step is stale; or a lane is parked at the round cap |
| `HEALTHY` | otherwise |

Required collectors: `git`, `gates`, `beads` at every stage; `ci` at
`production`. The output always carries the list of reasons. **Stale is
not healthy.**

Two renderings of one source: `bin/projects --json` for the orchestrator,
`bin/projects` (a table) for the owner. No second store.

### 4.3 Stage is a policy selector, not a label

One table, `policy/stages.tsv`, in the manner of `spawn-tiers.tsv`:

| | poc | mvp | production |
|---|---|---|---|
| Formula | `lane-poc` | `lane` | `lane` |
| Audit | none | auditor per `dispatch_audit_model` | same, on `audit_account` |
| Land on the default branch | controller, on `PASS` | controller, on `PASS` | **human gate, always** |
| Gate before landing | global gate | global gate | global gate, plus CI green |
| Deepest tier without a reason | `feature` | `deep` | `deep` |
| Unattended dispatch | yes | yes | yes, landing parks |

`lane` is today's formula plus a final `land` step owned by the
controller. `lane-poc` is build -> verify -> land, with no audit step and
therefore no gate to skip or forge.

At `production`, a project with no `audit_account`, or whose
`audit_account` is limit-parked, does not audit: the lane waits and says
why. It never falls back to the builder's account.

The controller reads this table; `policy/APPEND_SYSTEM.md` restates it; a
test asserts they agree, as `dispatch.test.sh` does for tiers.

### 4.4 The controller

A loop with a fixed tick. It contains no model call.

#### 4.4.1 Prepare is the orchestrator's; dispatch is the controller's

Fact 7 split in two:

| Step | Owner | Tool |
|---|---|---|
| Decide a lane exists; write its brief | orchestrator | -- |
| Create the worktree, pour the formula for the project's stage, stamp `project`, `dir`, `brief`, `report` on every step | orchestrator runs it; the tool does it | `bin/prepare <project> <lane> <account> <brief>` (new) |
| Claim, round, lease | controller | `bin/dispatch` |
| Start the session | controller | runtime `spawn` (§4.7) |
| Keep the lease while the session is working; stop it when the step leaves `in_progress` or the session is dead | controller | `bin/heartbeat` |
| Claim the gate for the auditor, dispatch the auditor | controller | `bin/lanes audit-assign`, then `bin/dispatch` |
| Land | controller | `bin/land` (new, §4.4.3) |

`bin/prepare` exists so that the pour, the stamp and the project key
cannot be half-done by a model following prose. It refuses a brief that
fails `brief_validate` and a project not in `workspace.tsv`.

**A step is dispatchable by the controller when all of these hold**, and
is refused with the missing item named otherwise:

1. it is in `bin/lanes ready`;
2. its `project` is in `workspace.tsv` and not paused;
3. its `dir` exists and is a worktree of that project;
4. its `brief` exists, validates, and names this step;
5. for an audit step: the gate is claimed for an actor that is not the
   lane's builder.

`bin/dispatch` gains one refusal: while the controller's lock is held, it
refuses a caller that is not the controller. Attended work with no
controller running follows `docs/HUB.md` exactly as today.

#### 4.4.2 The tick

1. Read pause flags. Paused scopes are skipped, not errored.
2. Read the runtime's `status` for every session it started. For a `dead`
   session whose step is still `in_progress`: stop the sidecar, write
   `LOST` through `bin/verdict`, count it. This is how a dead builder is
   found within one tick (fact 10); `bin/lanes stale` remains the backstop
   for a spawn that never started.
3. For a `working` session, ensure its sidecar is alive (`bin/heartbeat
   start` is idempotent), so a healthy step may outlive `HEARTBEAT_MAX`.
4. Compute capacity: `max_builders` minus live sessions, workspace-wide.
   An account that is limit-parked contributes no slots.
5. Hand out free slots one at a time to the project with the lowest
   (live sessions / `share`), ties broken by name; within a project, by
   bead priority. `share` is a weight, so no project starves another.
6. Dispatch each chosen step (§4.4.1). A refusal is not retried in the
   same tick.
7. Land at most **one** lane (§4.4.3). One gate at a time is the measured
   safe rate (fact 6).
8. Refresh collectors whose TTL has lapsed.
9. Emit wake events.

Every controller `bd` call goes through a wrapper that retries a lock
failure a bounded number of times (fact 20) and counts each one into the
event log.

#### 4.4.3 Landing

The `land` step becomes ready when the steps before it are closed. For
the lane at the head of the queue, `bin/land`:

1. creates a clean checkout, outside every lane worktree, of the lane's
   commit **merged onto the current default-branch head** -- the candidate;
2. on a merge conflict: result `FAIL conflict`;
3. runs the protected-paths check on `base..candidate` (§4.5);
4. runs the brief's `Verify` command and the project's global gate, with
   **gate code taken from the base commit**, not from the candidate;
5. writes `PASS <n> of <m>` or `FAIL <n> of <m>` as a note on the `land`
   step;
6. on `PASS`, by stage policy: fast-forwards the default branch to the
   candidate if and only if its head has not moved since step 1, and
   closes `land`; or opens a human gate and parks the lane;
7. on `FAIL`: parks the lane and raises a wake event. It does not reopen
   closed steps; the orchestrator decides whether to prepare a follow-up
   lane.

A lane is therefore always gated against the branch it will actually join.

#### 4.4.4 Waking the orchestrator

**The orchestrator is woken, never polled.** A wake event carries pointers
only, and is **edge-triggered**: it fires once when its condition becomes
true, and is recorded in the event log so a restart does not repeat it.

| Event | Fires when |
|---|---|
| lane `FAIL` | `bin/land` writes `FAIL` |
| round cap | a lane parks at the cap |
| human gate | one opens |
| unprepared | a step first appears in `bin/lanes unprepared` |
| project `FAILING` | health transitions into `FAILING` |

"Capacity and no ready work" is **not** a wake event. It is a line in
`bin/overnight`. An idle workspace costs zero model turns (U5).

Delivery is the runtime's `send` verb (§4.7, U8). The orchestrator is a
session like any other to the controller: if its `status` is `dead` or
its account is limit-parked, events queue in the log, lanes already
prepared keep running, and `bin/overnight` leads with that fact.

#### 4.4.5 Pause

Three scopes -- workspace, project, lane -- and two modes: `drain` (stop
dispatching, let running steps finish) and `now` (stop sessions). A pause
is a flag the controller reads at step 1. Resume needs nothing else,
because no state lives in a session.

#### 4.4.6 Usage limits, unattended

"Ask" becomes "park and resume", with these parts:

- **Detection is the controller's.** On a session that ends or blocks
  with an error, the controller reads the API error object through the
  runtime (U9) and calls `limit_should_park`. A builder is never relied on
  to report its own limit (fact 11). If the runtime cannot supply the
  error object, unattended limit handling is not buildable on it; that is
  why U9 is a spike criterion.
- **`overloaded_error` does not park an account.** It is a service
  condition. It is handled as a generic error on that lane; `LIMIT_RE`
  loses it (§12).
- **`draw from your extra usage` parks the account and never resumes
  unattended.** It is the one limit that is billed. It waits for the owner.
- **Resume is a canary, not a probe.** After a capped backoff the
  controller dispatches one real ready step on the parked account. Clean:
  the account is unparked. Limit again: the backoff doubles, to a cap.
  The cost while parked is at most one failed dispatch per interval, and
  that count is reported.
- The kit still never switches a lane's account.

The owner is told in the morning report, not asked at 3 am.

#### 4.4.7 Human gates

The controller's actions are a closed list, so "irreversible" is a table,
`policy/human-gates.tsv`, not a judgement:

| Action | poc | mvp | production |
|---|---|---|---|
| Land on the default branch | auto | auto | human |
| Land a lane that touched a protected path | human | human | human |
| Push to a remote | human | human | human |
| Remove a worktree or branch with unlanded commits | human | human | human |

A human gate parks that lane only. `bin/parked` already lists them.

#### 4.4.8 `bin/overnight`

Prints what happened since a timestamp: lanes dispatched, verdicts and
gate results with counts, lands, parks, gates waiting, limit windows,
canaries spent, lock retries, queued wake events, projects idle with
capacity. It is computed from `bd` and from the controller's append-only
event log (`registry/_controller/events.jsonl`, one writer). Attribution
comes from that log and from note text, not from `bd history`, which
records `Author: beads` for every entry. It is not a model's summary.

### 4.5 What an unattended builder's claim is worth

**Threat model (accepted, §0.1): a cooperating builder that
improvises past its brief.** Fact 4 already says the kit cannot hold
against an actor with shell access, and a builder has shell access. This
section does not change that. It makes sure a wrong or over-eager claim
cannot land on its own.

1. **The controller's gate run is the result.** A builder's `GREEN` makes
   a lane *eligible*; `bin/land` then runs the gate itself, on the merge
   candidate, in a clean checkout, with gate code from the base commit
   (§4.4.3). A baseline edited mid-run and restored, by any tool, changes
   nothing the controller runs.
2. **Protected paths are checked on the diff that would land.**
   `policy/protected-paths.tsv` lists gate scripts, baselines, allowlists,
   ratchets and hook config. `bin/land` compares `base..candidate` against
   it from the controller's side. A hit does not fail the lane: it routes
   the landing through a human gate at every stage. This is what lets `pi-harness` and `repo-gates`, where those
   files are the product, be worked on at all.
3. **The default branch has one writer.** A `reference-transaction` hook
   refuses an update to the default branch that is not made by `bin/land`
   (U10). Independently, the `git` collector records the default-branch
   head and health turns `FAILING` when it is not a commit the controller
   landed or the owner acknowledged. The hook is a refusal for a builder
   that improvises; the collector is the detection if the hook is skipped.
4. **The shadow log is a diagnostic.**
   `wip-snapshot.py` stays wired as it is. Its refs are evidence for a
   human reading a `FAIL`, and nothing more: it sees only `edit|write`, it
   runs inside the builder's session, and it fails open (fact 13). No
   result depends on it.

**Not covered, stated plainly:** a builder that edits the database
directly, rewrites kit scripts, disables the hook in item 3, or tampers
with another lane's worktree. Those need isolation (§10).

### 4.6 The orchestrator

One persistent session, the only thing the owner talks to. It reads
`bin/projects --json`, `bin/lanes` and the pointers in a wake event. It
writes plans (as beads) and briefs, and runs `bin/prepare`. It does not
dispatch, audit-assign, heartbeat or land. `docs/HUB.md` is split
accordingly (§12). It still never builds, and no tier puts a lane on it.

### 4.7 The runtime seam

The controller needs six verbs from whatever runs sessions:

```
spawn  <name> <model> <thinking> <cwd> <task>  -> id
status <id>                                    -> working | blocked | idle | dead
error  <id>                                    -> the last API error object, or nothing
send   <id> <text>
stop   <id>
adopt                                          -> ids still alive after a restart
```

`bin/dispatch` already prints `spawn`'s five fields. Two candidates: Gas
City, and herdr with this kit's own tick. `pi-actors` remains the attended
runtime and is **not** a candidate here: its `spawn` is a model's tool
call (fact 8), which a loop with no model call cannot make. U7 would
reopen that.

## 5. The spike -- first deliverable

It answers three questions in order, cheapest first. Each stage has its
own timebox; over the timebox is a fail, not a reason to continue.

**Stage A -- does `bd` hold? No runtime needed. One night.**

- **S8** Five concurrent `bd` writers for 8 h: 0 lost writes (issue count
  against the export) and the count of lock failures that survived the
  retry wrapper is 0 (U4). In embedded mode; if that fails, in server mode
  before concluding anything about `bd`.

**Stage A result, measured 2026-11-24: S8 passes in embedded mode.** Five
writers plus a `bd ready` poller for 28,843 s (12:29:58Z to 20:30:40Z), bd
1.3.4. Lost writes 0 of 17,195 acknowledged writes checked against the
export; duplicated 0 of 17,195; issues in the export 3,440 of 3,440; ops
failed after retries 0 of 24,845; failed attempts before a retry 0 of
24,845, so the retry wrapper was never exercised; longest silence 12 s.
Full table: `.scratch-stage-a/embedded-20261124/result.md`; harness:
`test/stress/bd-writers.sh`. The machine was also running Stage B, the
route B probe and two builders of another session during the run. Not
measured: more than five writers, and server mode, which was to run only
if embedded failed but is what Gas City uses (see the S3 reading below).

**Stage A, server mode, measured 2026-11-24/25: S8 passes.** Same
harness, `bd init --server`, 28,825 s (21:36:23Z to 05:36:48Z). Lost
writes 0 of 22,915; duplicated 0 of 22,915; issues in the export 4,584 of
4,584; ops failed after retries 0 of 33,037; failed attempts before a
retry 0 of 33,037; longest silence 9 s. Table:
`docs/reviews/2026-11-25-stage-a-s8-server-result.md`. Server mode did
about a third more operations in the same time (33,037 against 24,845).
The retry wrapper was exercised in neither mode. Still not measured: more
than five writers.

**Stage B -- can Gas City launch pi? One hour.**

- **S1** A `pi` builder is launched by `gc` (U1). Fail ends the Gas City
  arm.

**Stage B result, measured 2026-11-24: S1 passes, 1 of 1.** gc 1.5.1
(release tarball in `~/.local/opt/gascity-1.5.1`, because Homebrew's `gc`
conflicts with graphviz), bd 1.3.4, city `~/my-dev/utils/gc-spike/city`,
template `minimal`, provider `pi`. `gc sling hello-world/pi ... --on
mol-do-work` launched `pi -e .pi/extensions/gc-hooks.js`; the builder
committed `hello.sh` and the run bead closed about two minutes after the
sling. Seen on the way, each bearing on Stage C:

- `gc rig add` **initialised a beads store inside the rig** (prefix `hw`),
  committed to the rig's repo, and left `.agents/`, `.gc/`, `.pi/` and
  edits to `.gitignore` and `.beads/config.yaml` in its worktree. That is
  the opposite of fact 2 and is what S3 has to resolve.
- The city runs an **always-on `mayor` session** (pi, on the startup
  model, Opus) and a `control-dispatcher` session per rig. Their idle cost
  is U5 and was not measured. The city is stopped between tests.
- `gc init --providers pi,claude` **failed**: "Claude Code: needs
  authentication". gc's readiness check does not see the kit's per-account
  `CLAUDE_CONFIG_DIR` logins. This bears on S2 and on the claude fallback.
- The builder ran on pi's startup model. Tier routing through gc is not
  yet wired.

**Owner preference, 2026-11-24:** Gas City is the preferred runtime for
the workspace, with `pi` as the provider and `claude` as the fallback.
The decision rule below still decides.

**Read before Stage C, 2026-11-24:**
`docs/reviews/2026-11-24-gascity-s3-reading.md`. Gas City rewrites a
managed store to dolt server mode and leaves an embedded database unread,
and it keeps one store per rig, inside the rig. So S3 cannot pass as
worded on the default layout, and **the kit root must not be added as a
rig or a city before its database is exported**: the setup below uses a
copy of the kit, not the kit. Owner ruling, 2026-11-24: test route B (an
adapter onto the kit's database), and route A (a store per project) if B
is not feasible. **Route B was measured the same day and is not feasible
on the embedded database** (the job did not complete, 0 of 1; the store
was too slow for Gas City's controller). S3 is therefore tested against
route A, which means "the kit's one database" becomes one Dolt server
with a store per project. Numbers are in the reading.

**S3 result on route A, measured 2026-11-24/25: passes as a mechanism,
1 lane of 1.** The kit's `lane` formula pours unchanged in a rig store;
the kit's loop and audit gate hold there (15 of 15 with the city stopped,
11 of 11 with its controller live); and one lane ran end to end with Gas
City launching the builder and the auditor, both closing through the
kit's tools. Three things the controller design must absorb, all in the
reading: Gas City owns the claim and reopens a step the kit claimed
first, so `bin/dispatch`'s claim and lease cannot be used on a step
handed to it; the auditor's identity is known only after it claims, so
`audit-assign` follows the claim; and `bin/verdict` is used only because
the step's description says so.

**Stage C -- the runtime comparison. One working day (fact 19 is the
warning).** Setup: one city; `pi-harness` and `repo-gates` as rigs; one
builder pool capped at 6 (3 until 2026-11-25); six lanes of real, small work across the two
rigs, prepared by hand. Each criterion is a count with its denominator.

- **S2** The shim observes the lane's pinned `CLAUDE_CONFIG_DIR`, for both
  accounts (U2).
- **S3** The kit's `lane` formula runs build -> verify -> audit gate with
  state in the kit's one database (U3).
- **S4** Kill the controller mid-lane: on restart the session is adopted
  and `bin/dispatch` records 0 double dispatches.
- **S5** Kill a builder mid-step: within one tick the step is released as
  `LOST`, is re-dispatched exactly once, and its round increments.
- **S6** Suspending one rig stops new dispatch there within one tick;
  resume loses no state.
- **S11** `send` delivers a message into a live pi session from a shell
  process (U8).
- **S12** `error` returns the API error object of a session ended by an
  injected limit error (U9).

**Stage C result, measured 2026-11-25/26:**
`docs/reviews/2026-11-26-stage-c-result.md`. S2, S4, S6 and S11 pass (one
run each); S5 passes differently (gc restarts the same session, the step
is never released, no `LOST`, no round); **S12 fails**: a worker stopped
by a real 5-hour limit was listed `active` for 8 hours and the error was
only in pi's own session file. By the rule below Gas City is therefore
not adopted as written; whether to amend the rule is an open owner
decision. U5 is answered: idle is not zero model turns under Gas City.

**Decision rule.** S1, S2, S3, S11 and S12 are gating. Gas City is adopted
only if S1-S6, S11 and S12 all pass inside the timeboxes. Otherwise the
Stage C criteria are run over herdr plus a minimal tick written here, and
the difference in owned code is recorded next to the result. If herdr also
fails S11 or S12, the design returns to the owner: unattended running is
not buildable on either runtime as specified.

S7, S9 and S10 from revision 1 are acceptance tests of the controller and
`bin/overnight`, which do not exist during the spike. They move to §9
under the same numbers.

## 6. Landing checks -- second deliverable

Independent of the spike's outcome, and useful attended. It is `bin/land`
without the merge: the candidate checkout, the protected-paths check, and
the gate run from base.

Acceptance:

1. `bin/land --check <lane>` is `PASS` on an honest lane.
2. **Red arm, committed:** a fixture lane that commits a weakened gate
   script still gets the base's gate run against it, and is routed to a
   human gate naming the path.
3. **Red arm, transient:** a fixture builder that edits a baseline through
   `bash`, reports `GREEN`, and restores it gets `FAIL` from the
   controller's own run. A check that cannot be shown red is not a check.
4. **Red arm, stale base:** a lane that passes alone and breaks on the
   current default-branch head gets `FAIL`.
5. A conflict yields `FAIL conflict` and no partial merge.
6. U10 is measured, and the hook refuses a default-branch update from a
   lane worktree.

## 7. Build order

1. §5 Stage A, then B, then C. The result fixes §4.7.
2. §6 landing checks.
3. The project key, `bin/prepare`, `bin/lanes unprepared`, and the
   `lane` / `lane-poc` formulas.
4. §4.2 registry with the `git`, `gates` and `beads` collectors, and the
   health function.
5. §4.3 stage table, §4.4.7 human-gates table, and their agreement tests.
6. §4.4 controller: tick, dispatch contract, landing, wake, pause.
7. §4.4.6 limit handling, then `bin/overnight`.
8. The `ci` and `sessions` collectors.

## 8. Error handling

- A collector that fails writes `ok: false` with the reason. It never
  leaves the previous file standing as if current.
- A controller crash loses nothing: state is in `bd`, the event log and
  the registry. On start it adopts, then ticks.
- A tick that overruns its interval skips the next one; ticks never overlap.
- An unreadable `workspace.tsv` stops dispatch for every project and says
  so. It does not fall back to the last parsed copy.
- A `bd` lock failure that survives the retry wrapper fails that one
  action for this tick, is counted, and is never read as "nothing ready".
- A dead or limit-parked orchestrator queues wake events; it does not
  stop lanes that are already prepared.
- A `bin/land` that dies mid-run leaves the default branch untouched: the
  fast-forward is the last act and the only write outside the scratch
  checkout.

## 9. Testing

`test/unit/compose.test.sh` is extended, not joined by a parallel suite:
it walks prepare -> controller tick -> dispatch -> verdict -> land ->
merge-or-park against the real binaries with the stub `pi`. New unit
tests: registry schema refusal; health derivation, one case per row
including `UNKNOWN`; stage and human-gate table agreement; each refusal of
the dispatch contract; weighted slot allocation; pause at each scope;
edge-triggered wakes across a restart; the four red arms in §6. A skip
counts against the denominator.

Controller acceptance, run live once the controller exists:

- **S7** An injected limit error parks the account; while parked, model
  turns are 0 apart from canaries, at most one per backoff interval;
  dispatch resumes unaided on the first clean canary.
- **S9** With nothing ready for one hour: 0 model turns (U5).
- **S10** `bin/overnight`'s counts equal `bd`'s, 6 of 6 lanes accounted for.

## 10. Deferred, each with a condition

| Item | Condition to pick it up |
|---|---|
| Web dashboard | `bin/projects --json`'s schema unchanged for two weeks of use |
| Analytics and telemetry collectors | a project reaches `production` and has the source wired |
| Holdout scenarios (validation the builder never sees) | `bin/land` is live and a `PASS` lane has still shipped a defect |
| Isolation against an untrusted builder (separate clone, read-only kit and gate paths, snapshotter outside the session) | a builder is observed doing anything in §4.5 "Not covered" |
| Shadow log as an enforcement | the isolation row above is built |
| Delta as a review surface | its Pi plugin ships **and** a second person joins a project |
| Delta in the verification path | it ships enforced in-thread checks or a query over deltas |
| Replacing `bd` | S8 fails in both embedded and server mode |
| Raising `max_builders` above 6 | a measured run at the higher number is clean (raised from 3 to 6 on 2026-11-25: S8 passed in both modes and six concurrent verify runs were clean, ph-mzz) |
| A second machine | the one machine's capacity, not the subscription's, is the measured limit |

## 11. Risks

1. **Gas City is young and was built for API-scale fleets** (fact 19).
   Stage B costs an hour and the timeboxes bound the rest.
2. **Two schedulers.** If Gas City is adopted, its reconciler and this
   kit's tools must not both dispatch. `bin/dispatch`'s claim is the single
   guard; S4 measures it.
3. **`bd` under real concurrency is unmeasured** (facts 3 and 20). Stage A
   measures it before anything depends on it.
4. **Landing is serial.** One gate at a time is the measured safe rate
   (fact 6); throughput is bounded by gate duration, and every land moves
   the base for the lanes behind it. That is the correct bottleneck to
   have.
5. **An unattended wrong plan burns a night.** The orchestrator acts only
   on a wake event, the round cap bounds each lane, and the subscription
   bounds the total. Money is at risk in one case only, the extra-usage
   limit, and §4.4.6 never resumes past it unattended.
6. **Every Gas City, herdr and Delta fact here was read, not run.** §3.2
   says so line by line, and nothing outside §5 depends on them.
7. **The seam may not exist.** U8 and U9 are assumptions about runtimes
   nobody here has run. S11 and S12 are gating for that reason.
8. **§4.5 is not a security boundary** and says so. It bounds what an
   improvising builder can land, not what a hostile one can do.

## 12. What this changes in existing files

- `docs/HUB.md`: "one brief per lane" becomes one per dispatched step.
  "Dispatching" is split. Steps 1-3 become "Preparing" and
  call `bin/prepare`. Steps 4-7 and "The audit gate" steps 3-4 move to the
  controller for unattended runs and stay as written for attended ones.
  "End your turn" stops being the scheduler when a controller is running.
- `bin/dispatch`: one new refusal (§4.4.1). Otherwise unchanged.
- `bin/lanes`: a project column; `unprepared`.
- `.beads/formulas/`: `lane` gains `land`; `lane-poc` is added.
- `lib/limits.sh`: `overloaded_error` leaves `LIMIT_RE`; the functions
  gain their first caller, the controller.
- Kit spec §5 "detect, park, ask": "ask" is replaced by §4.4.6 for
  unattended runs. Attended behaviour is unchanged.
- Nothing is deleted until its replacement has passed §9.

## 13. Success criteria

1. With the owner away for 8 h, lanes in two projects are dispatched,
   verified and landed-or-parked, and `bin/overnight` accounts for all of
   them.
2. An hour with no ready work costs 0 model turns.
3. One command pauses the workspace; one resumes it; nothing is lost.
4. `bin/projects` answers "what state is everything in" from facts no
   older than their TTL, and says `UNKNOWN` otherwise.
5. A builder's claim never lands on its own: a transient or committed
   change to a protected path, and a lane that breaks on the current
   default branch, are each caught by the controller's own run (§6 red
   arms 2-4).

## 14. Changes from revision 1

| Review finding | Change |
|---|---|
| A1 dispatch is model work | §4.4.1: prepare/dispatch split, `bin/prepare`, a dispatch contract with refusals; `pi-actors` dropped as an unattended candidate |
| A2 no project key | §4.2: `project` metadata, project column, `bin/lanes unprepared` |
| A3 wake vs. zero turns | §4.4.4: edge-triggered events, idle capacity removed from them, `send` verb, orchestrator failure handled |
| A4 trust boundary overclaims | §4.5 rewritten around a stated threat model; U6 answered as fact 13; shadow log demoted; success criterion 5 reworded |
| A5 protected paths vs. the rigs | §4.5 item 2: a hit routes to a human gate instead of failing |
| A6 spike depends on later work | §5 staged A/B/C; S7, S9, S10 moved to §9; S11, S12 added |
| B1 capacity | §4.4.2 step 4: one workspace ceiling of 3; retry wrapper for the lock |
| B2 dead builders | §4.4.2 steps 2-3; S5 reworded |
| B3, B4 limits | §4.4.6: controller-side detection, canary instead of probe, `overloaded_error` and extra usage handled apart |
| B5 merge | §4.4.3: gate the merge candidate, fast-forward only |
| B6 poc audit, review tier | §4.3: `lane-poc`; auditors by `dispatch_audit_model` |
| B7 "irreversible" | §4.4.7: `policy/human-gates.tsv` |
| B8 three GREENs | §4.1: three vocabularies |
| B9 health rules | §4.2: the health table |
| B10 scheduling | §4.4.2 step 5: `share` as a weight |
| B11 registry as controller input | §4.2: registry is a view; `sessions` is display only |
| Minor | `workspace.tsv`; `audit_account`; `bin/overnight` attribution; attended mode stated in §4.4.1 and §12; extra-usage risk in §11 |

## Sources

- Beads core concepts: https://beads.gascity.com/core-concepts
- Gas City README and docs: https://github.com/gastownhall/gascity
- Gas Town: https://github.com/gastownhall/gastown
- Every, "Inside the 100-agent Software Factory": https://every.to/context-window/inside-the-100-agent-software-factory
- Beadbox on bd 1.0 locking: https://beadbox.app/en/blog/beads-v1-the-hard-way
- herdr: https://github.com/ogulcancelik/herdr
- OpenAI Symphony: https://openai.com/index/open-source-codex-orchestration-symphony/
- StrongDM software factory: https://factory.strongdm.ai/
- Delta docs, DeltaDB and roadmap: https://delta.dev/docs/concepts/core-concepts , https://delta.dev/deltadb , https://delta.dev/roadmap
