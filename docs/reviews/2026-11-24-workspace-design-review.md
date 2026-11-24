# Review: workspace design (sub-project 6)

Date: 2026-11-24. Subject: `docs/specs/2026-11-24-workspace-design.md` (draft).
Method: the spec read against this repo's code and docs, plus
`~/.claude/hooks/wip-snapshot.py`. Nothing was executed; no vendor claim
(Gas City, herdr, Delta) was checked.

## Verdict

The direction is sound and the spec is honest about what it has not
measured. It is not ready to build from. The controller is described as
"dispatch through `bin/dispatch`, unchanged", but most of what dispatching
needs today is done by a model, and the spec does not say who does it
unattended. The trust boundary in §4.5 claims more than its mechanism can
deliver. The spike cannot finish in its timebox because its pass criteria
need things that build-order steps 5 and 7 create.

Findings are ordered by how much they change the design.

## A. Blocking: the design does not close

### A1. A deterministic controller cannot do what "dispatch" means today

`bin/dispatch` only claims the step and prints five fields
(`bin/dispatch:112`). Everything around it in `docs/HUB.md` "Dispatching"
is done by the hub model:

| Step | Today | In the spec |
|---|---|---|
| `bin/lane new`, keep the dir | hub | not assigned |
| `bd mol pour lane`, stamp `report`/`brief` metadata | hub | not assigned |
| Write the brief | hub | orchestrator (§4.6) |
| Call `spawn` | hub, as a pi-actors tool call | "runtime seam" |
| `bin/heartbeat stop` on report | hub | not assigned |
| `bin/lanes audit-assign`, dispatch the auditor | hub | not assigned |

Consequences:

- A bead being in `bin/lanes ready` does not make it dispatchable. It also
  needs a lane worktree, a validated brief and stamped paths. The spec
  needs a definition of "dispatchable by the controller" and a refusal when
  a piece is missing.
- `verify` and `audit` steps become ready on their own once `build`
  closes. Each needs its own task and actor; the audit needs a different
  actor and `audit-assign` first, or the gate is open to anyone
  (`docs/HUB.md` "The audit gate" step 3). The tick in §4.4 has no step for
  any of this.
- `spawn` is a model tool. With `pi-actors` as the runtime, a loop with "no
  model call" has no way to spawn. So the "baseline" candidate in §4.7
  cannot be driven by this controller at all, and is not a real third arm.

### A2. Nothing ties a bead to a project

§4.4 step 4 reads "the ready frontier per project (`bin/lanes ready`)".
`beads_dispatchable` (`lib/beads.sh:168`) returns `<id>\t<title>` from one
database; the lane formula has one variable, `lane`. There is no project
field on a bead, a lane or a brief. Per-project frontier, per-project
pause, `share`, the stage lookup at merge time and the `beads` collector
all depend on a key that does not exist. This is a schema decision (label,
metadata, or formula variable) and belongs in the spec.

The `beads` collector also lists "in progress" and "parked ... via
`bin/lanes`". `bin/lanes` has neither; parked is `bin/parked`.

### A3. The wake list contradicts the zero-turn criterion

§4.4 wakes the orchestrator for "a project with capacity and no ready
work". S9 and success criterion 2 require 0 model turns during an hour with
nothing ready. Both cannot hold. Related gaps:

- Wake events are not said to be edge-triggered. A level-triggered "project
  is RED" fires every tick.
- No mechanism is named for a shell loop to wake a persistent pi session,
  and the seam's four verbs have no `send`.
- The orchestrator is itself a session on one account. If that account is
  limit-parked, or the 8 h session compacts or dies, nothing in the spec
  notices. It needs a row in §8.

### A4. §4.5 does not deliver "a check it cannot reach"

I read `wip-snapshot.py` (96 lines), which answers U6. It:

- writes to `refs/wip/<agent>`, not `refs/lane-shadow/<lane>`;
- snapshots only the one path named in the tool input, not the worktree;
- skips an edit that changes nothing, so "N events, N commits" (§6
  acceptance 2) is false as written;
- fails open on every error, by design;
- runs inside the builder's own session (`extensions/cc-hooks.ts`), with
  the builder's permissions, on `edit|write` only.

So, whether adopted or rewritten along the same lines:

- A builder that edits a baseline with `bash` (`sed -i`, `git checkout`,
  a script) produces no shadow step. The red-arm fixture in §6 would pass
  while the real bypass stays open.
- The builder can write or delete the shadow ref, since it shares the git
  directory.
- "Agents never push the default branch" has no refusal behind it. A lane
  worktree shares `.git` with the main checkout; `git update-ref
  refs/heads/main` works from a lane. This breaks the spec's own rule in
  §1 that anything remembered becomes a refusal.
- The controller gates "a clean checkout of the lane's commit". The gate
  scripts in that checkout are the lane's. A committed gate edit is run as
  the verdict unless gate code is taken from the base commit.

`docs/HUB.md` already states the limit: against an actor with shell
access, none of the kit's controls hold. The spec should state its threat
model and pick one. Either "cooperating builder that improvises", in which
case §4.5 items 2-3 are a drift detector and success criterion 5 should
say so. Or "untrusted builder", in which case it needs OS-level isolation
(separate clone, read-only gate paths, a snapshotter outside the session),
and that is a different, larger project.

### A5. Protected paths collide with the spike's own rigs

`policy/protected-paths.tsv` lists gate scripts, baselines, allowlists and
hook config. The spike's rigs are `pi-harness` and `repo-gates`, where
those files are the product. A legitimate lane there is RED by
construction. The table needs a per-brief exception tied to "Files in
scope", and a rule for who may grant it.

### A6. The spike depends on things it is meant to precede

- S10 needs `bin/overnight` (build step 7).
- S7 needs limit park, probe and resume (build step 5).
- S4 and S5 need the controller's stale handling.
- S8 (five `bd` writers, 8 h) and S10 say nothing about Gas City. They
  pass or fail identically on either arm, so "all ten passing adopts Gas
  City" lets runtime-neutral results decide a runtime question.

One day plus one night does not cover that. Suggested split:

1. An hour: S1 alone. Fact 12 says pi is not a listed provider; if `gc`
   cannot launch `pi`, the arm ends before any setup.
2. Now, with no runtime: S8, in both modes. It gates everything else.
3. The runtime comparison on S1-S6 only.
4. S7, S9, S10 become acceptance tests of the controller, not of the spike.

## B. Significant: wrong or underspecified

1. **Capacity formula.** §4.4 step 3 computes "per account, `maxSessions`
   minus live lanes". Fact 5 says `maxSessions` is per pi process, not per
   account. The measured ceiling is 3 concurrent builders in total
   (`docs/HUB.md`). Two accounts would read as 6. The controller's own `bd`
   reads each tick are a further writer against a non-blocking lock (fact
   14); `beads_as` has no retry.
2. **Dead builders are not stale for up to an hour.** The heartbeat is a
   sidecar bounded by issue state and `HEARTBEAT_MAX=3600`
   (`lib/heartbeat.sh`), not by the builder process. A killed builder keeps
   a live lease until the sidecar times out. S5 as written would take up
   to 65 minutes. Conversely, a healthy lane longer than an hour goes
   stale. The controller should release on the runtime's `status = dead`
   and stop the sidecar itself.
3. **Limit detection has no caller.** `limit_match` and
   `limit_should_park` are called from nowhere in `bin/`, `lib/` or
   `extensions/`; `PARKED-LIMIT` is written by whoever runs `bin/verdict`.
   A builder that has hit its limit cannot take the turn to do that. The
   input contract demands the API's own error object, and the spec does
   not say how a shell controller gets it from a runtime.
4. **The probe is a model call.** "Probes with capped backoff ... resumes
   on the first clean response" spends quota on the parked account, and
   S7 requires 0 model turns while parked. Also `LIMIT_RE` matches
   `overloaded_error`, which is a service condition, not an account limit;
   unattended, that parks every lane on a healthy account.
5. **Merge is under-designed.** The gate runs on the lane's commit, not
   on the merge result. After the first merge of the night, every later
   lane is verified against a base that no longer exists. Needed: rebase
   or merge first, gate the candidate, then fast-forward; and a rule for
   conflicts (park with what verdict?).
6. **`poc` skips audit, S3 forbids editing the formula.** The `lane`
   formula has a `human` gate on `audit`. Skipping it means a second
   formula or the controller closing the gate, which is the forge HUB.md
   warns about. Also "review tier" is `adhoc` in `spawn-tiers.tsv`, not a
   lane tier, so `bin/dispatch` cannot route it today.
7. **"Irreversible" has no definition.** "Anything irreversible opens a
   human gate" leaves the classification to a model, which is the thing §1
   rules out. Needs a table.
8. **GREEN means three things.** Builder verdict, controller gate result,
   project health. §4.3's "controller, on GREEN" is ambiguous between
   them. Use distinct words.
9. **Health has no rules.** "A pure function of facts and stage policy"
   with no thresholds; `stages.tsv` has no health rows. As specified,
   nobody can implement or test the function.
10. **Scheduling.** "Order by bead priority, then by `share`" makes
    `share` a tie-break, not a weight. One project with many high-priority
    beads starves the rest.
11. **Registry as controller input.** Capacity depends on live sessions,
    but the `sessions` collector is build step 7 and the controller is
    step 5, and TTL-cached data is the wrong source for a dispatch
    decision. The controller should read sessions live from the runtime.

## C. Minor

- `workspace.toml` is the only TOML config next to four TSV tables, and
  "plain shell" collectors cannot parse it without Python 3.11.
- One `account` per project, but production audit needs "a different
  account from the builder". With one account parked, production stops.
- `bin/overnight` "since a timestamp": `bd history` records `Author:
  beads` regardless of actor (HUB.md), so attribution in that report is
  weaker than it reads.
- §12 says attended behaviour is unchanged, yet moving dispatch into the
  controller changes the attended flow too. Say which mode owns `spawn`.
- Risk 5 says no money is at risk. `LIMIT_RE` includes "draw from your
  extra usage", which is billed; an unattended night can reach it.

## What holds up

- Facts 1-8 match the repo (metadata, bd 1.3.4, risk 3 wording, the 3
  session default, the 115 s to 662 s measurement, the cc-hooks row,
  `LIMIT_PARK_AFTER=2`).
- Deterministic controller, model as claim, controller as verdict.
- `UNKNOWN` instead of last-good; one writer per file; stale is not green.
- Stage as a policy table with an agreement test.
- Deferred items carry conditions; vendor claims are marked unexecuted.

## Recommended changes before building

1. Write the controller's dispatch contract: what makes a step
   dispatchable, and who performs each row of the A1 table.
2. Add a project key to beads and lanes (A2).
3. State the threat model and rewrite §4.5 and success criterion 5 to
   match it (A4, A5).
4. Restructure the spike (A6); run S8 first.
5. Rewrite U6 as a fact from the reading above.
6. Fix the wake list against S9 and make wakes edge-triggered (A3).
7. Specify merge as gate-the-candidate (B5).

## Not done

- No command from the spec or the kit was run; counts: 0 of 0 measured.
- `repo-gates`' `LANES.md` quote was not confirmed (the file was not
  found at the path tried).
- Gas City, herdr, Delta and Beadbox claims were not checked against
  their sources.
- `pi-actors` was not read to confirm it has no non-model entry point for
  `spawn` (A1's last bullet rests on `docs/HUB.md` and the kit spec's
  fact 6).
