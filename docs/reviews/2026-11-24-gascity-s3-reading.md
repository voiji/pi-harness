# Gas City and the kit's one database — reading for Stage C, S3

Date: 2026-11-24. Gas City 1.5.1, bd 1.3.4.

S3 asks: does the kit's `lane` formula run build -> verify -> audit gate
**with state in the kit's one database** (U3)?

**Short answer: not as the kit stands. Nothing in the docs lets Gas City
use the kit's embedded database in place, and the default layout is one
store per rig. Two routes remain open, and both are owned work.**

Each line below says whether it was *read* (vendor docs, not executed) or
*seen* (on disk in the Stage B city, `~/my-dev/utils/gc-spike`).

## What blocks S3 as written

1. **Gas City does not run on embedded dolt; the kit does.**
   - Seen: the kit's `.beads/metadata.json` has `dolt_mode: embedded`,
     database `ph`. The spike city and its rig both have
     `dolt_mode: proxied-server`.
   - Read (`runbooks/managed-city-endpoints`, "Storage-mode drift"):
     `gc rig add`, `gc start`, `gc supervisor run`, `gc rig set-endpoint`
     and `gc beads city use-managed|use-external` all rewrite a managed
     scope to server mode, "because a Dolt directory opened in-process
     cannot be shared by the controller, every agent's `bd` and the
     dashboard at once."
   - Read, same section: after that flip the embedded database is left on
     disk **unread**, "and `bd` does not fail, it answers `[]` with exit
     0." Nothing copies rows across.
   - Consequence: pointing Gas City at the kit root would silently swap
     the kit's record for an empty one. **Do not `gc init` or `gc rig add`
     the kit root before the kit's database has been exported.**

2. **One store per scope, not one database.**
   - Seen: the city has database `hq` under `city/.beads/dolt/`; the rig
     has its own database `hw` under `hello-world/.beads/dolt/`, with its
     own proxy files. `gc sling` wrote the work bead and the workflow
     beads into `hw`.
   - Read (`reference/internal/beads-topology`): `bd` filters every query
     by the scope's prefix; from the city root `bd list` shows only the
     city's beads, "not a federated view across rigs". `gc bd --rig` only
     changes directory. "If you want a true cross-rig view, query Dolt
     directly."
   - Consequence: `bin/lanes`, `bin/parked` and the planned
     `bin/projects` each read one database today. Under the default
     layout they would have to loop over rigs.

3. **The store lives inside the project, and is committed to it.**
   - Seen: `gc rig add` made a commit in the rig, "bd init: initialize
     beads issue tracking" (5 files, 248 lines: `.beads/*` and
     `.gitignore`), and left `.agents/`, `.gc/`, `.pi/` untracked.
   - This is the opposite of the kit's rule that harness state never
     lands in the project being built (`docs/HUB.md`, "The one path
     rule").

## What already fits

4. **The formula format is the same family.** Read
   (`reference/specs/formula-spec-v2`): a formula is TOML with `[[steps]]`,
   `needs`, and `[steps.gate]` with `type` and `timeout`; a gate becomes a
   sibling gate bead that blocks its step until closed. That is the shape
   of the kit's `.beads/formulas/lane.formula.toml`. Gas City links
   formulas from a `formulas/` directory (city, pack, or a rig's
   `formulas_dir`) into `<scope>/.beads/formulas/`. Not executed: whether
   the kit's file cooks unchanged, and whether Gas City's own handling of
   `human` gates (the core pack mails the addressee) collides with
   `bin/lanes audit`.

5. **Stage A's server-mode arm is no longer optional under Gas City.**
   The spec runs server mode only if embedded fails. If Gas City is the
   runtime, the database is in server mode regardless, so the embedded
   result does not carry over.

## Routes that remain

| Route | What it is | One database? | Owned code | Not known |
|---|---|---|---|---|
| **A. Accept a store per rig** | Default layout. One Dolt server, one database per project. | No. One *server*. | Loops in `bin/lanes`, `bin/parked`, `bin/projects`; the `project` key becomes the prefix. | Whether per-project stores in project repos are acceptable to the owner (item 3). |
| **B. Exec beads provider** | `[beads] provider = "exec:<script>"`: Gas City calls a script per store operation; the script calls `bd -C <kit root>`. | Yes, the kit's. | The adapter script (the protocol lists about a dozen operations; unimplemented ones may return exit 2). | Whether `gc rig add` still initialises a store in the rig; whether the embedded database holds under the controller's call rate (Stage A measures five writers, not this); the docs say an exec store "cannot fence", so conditional writes are off. |
| **C. Kit root as the city, lanes in the city store** | Export the kit's database, `gc init` the kit root, import. Projects are rigs only for sessions. | Only if work for a rig can live in the city scope. | Migration, plus whatever routing that needs. | Whether `gc sling` can keep a rig's work beads in the city store. The docs read do not say; the one sling observed wrote to the rig. |

Read and ruled out for this purpose: `federation = "rig"` on a shared
store. The docs say this build "validates `federation` and `namespace`
but does not enforce them yet", and it is for two cities sharing one rig,
not for many rigs sharing one store.

## What this means for Stage C

- S3 cannot pass as worded on the default layout. It needs either a
  ruling that route A satisfies "one record" (one server, a store per
  project), or a first half-day spent on route B or C.
- The cheapest decisive test is route B's unknown: write the smallest
  adapter (create / get / list / update / close / ready), start a city
  with it, and see whether `gc rig add` leaves the rig clean and one
  `lane` pour lands in the kit's database. It should run against a
  **copy** of the kit's database, never the live one.

## Route B, measured 2026-11-24

Owner ruling, 2026-11-24: test route B; if it is not feasible, route A.

**Result: not feasible on the embedded database. The job did not
complete, 0 of 1, and the store was too slow for Gas City's controller.**

Setup: adapter `test/spike/gc-beads-kit` (about 130 lines), run against a
**copy** of the kit's database (`~/my-dev/utils/gc-spike/kitcopy`), city
`~/my-dev/utils/gc-spike/cityB` with `[beads] provider = "exec:..."`, one
sample rig. The live kit database was only copied, never written.

What worked:

- The adapter alone: 9 of 9 checks on create, needs, parent, scoped list,
  ready, children, dep-list, not-found and unknown-operation exit codes,
  and close. (A first run scored 9 of 16; its 7 failures were errors in
  the checks, which were then rewritten as the 9.)
- The city started on it and kept its own bookkeeping in the kit copy.
- The rig got **no bd store and no commit** (route A's item 3 goes away).
  It still got untracked `.agents/`, `.gc/`, `.pi/`, `.gitignore` and a
  `.beads/` holding only formula links, a routes file and a `.env`.

What had to be worked around:

- **Gas City routes by id prefix.** With one prefix, `gc sling` refused:
  "bead ph-zg02 (prefix "ph") does not belong to hello-b/pi (rig prefix
  "hb")". Worked around by minting the rig's prefix inside the one
  database (`bd create --id <prefix>-<random> --force`).
- **Agents find their work with plain `bd` in the rig, not through the
  adapter.** There it found no database, so the builder session reported
  "no work" and drained. Setting `BEADS_DIR` for the provider made the
  routed step visible to `bd ready` (checked by hand).
- A Go parent leaves SIGPIPE ignored, so `tr </dev/urandom | head` in the
  adapter never ended and every `create` was killed at 30 s. Fixed.

What did not work:

- **The job never ran.** After the `BEADS_DIR` fix the builder session
  sat in `start-pending` / `creating` and was recreated, for 7 minutes,
  until the city was stopped. No commit in the rig.
- **Latency.** 1,792 adapter operations: mean 2.0 s, worst 26 s against
  Gas City's 30 s kill, 187 (10%) at 5 s or more. An idle city with one
  rig issued about 100 operations a minute, and up to 13 adapter
  processes were queued at once. Each is a fresh `bd` opening the
  embedded database, so they serialize.
- **Gas City's own orders refuse an exec store.** `gate-sweep` failed
  every run with "gc bd: only supported for bd-backed beads providers".
- Closing a bead claimed by another actor needs `--force` (1 forced close
  in the adapter checks). Gas City's reference adapter forces every
  close, which is the bypass `docs/HUB.md` names as defeating the gate.

Confound: Stage A's five writers ran on the same machine throughout, and
the load average was 17 to 25 and briefly higher. The latency numbers are
therefore pessimistic, but the queueing is structural.

Not tested: route B with the kit's database in **server mode**, where
`bd` calls would not serialize on one file lock. That needs the kit's
database migrated first, and would still leave the orders failure.

Stage A was not harmed: 0 failed attempts before and after (7,604
operations at the end of this test).

By the ruling, **route A is next**, after Stage A has finished.

## Route A, first measurements 2026-11-24

Rig store of the Stage B city (`~/my-dev/utils/gc-spike/hello-world`,
`dolt_mode: proxied-server`, database `hw`). The kit's tools were pointed
at it with `PI_HARNESS_BEADS_DIR`.

- **The kit's `lane` formula pours unchanged**, gate bead included
  (`bd mol pour lane` in the rig: 5 ids, 1 of 1).
- **The kit's loop holds on a rig store, city stopped: 15 of 15.** Ready
  list, claim, `bin/verdict` refusing a bare count, build and verify
  closed GREEN, the builder refused on the gated audit step and on the
  claimed gate, `bin/lanes audit-assign`, `bin/lanes audit` refusing the
  builder, the auditor closing the gate, `bin/lanes gated`, `bin/lanes
  stale`.
- **Gas City's controller leaves a kit lane alone, city running: 11 of
  11.** An open kit lane sat through 5 `gate-sweep` orders unchanged
  (status, assignee, metadata, labels of all 5 beads). Then, with the
  controller live: the gate stayed open across a sweep, a claimed gate
  stayed the auditor's across a sweep, the auditor closed it, the lane
  surfaced in `bin/lanes gated`, and Gas City neither assigned the
  ready audit step nor started a session for the lane. No mail to
  `human`.

The refusal checks compare the bead's status after the attempt; none was
shown red by breaking the guard, so a refusal for an unrelated reason
would read the same.

Not yet run, and still needed for S3: **Gas City starting the builder for
a kit step** (route the step to a `pi` session that closes it through
`bin/verdict` against the rig store), and a second rig, so that
`bin/lanes` is seen needing one call per project.

What route A costs, now concrete: every kit tool takes the database from
`PI_HARNESS_BEADS_DIR` or the kit root, so with a store per project the
hub and the controller must name the project's store on every call, and
`bin/lanes`, `bin/parked` and the planned `bin/projects` must loop over
projects. The rig still carries Gas City's files and a committed
`.beads/`.

## Not done

- Nothing here was executed against the kit's database.
- `reference/config.md` (160 KB) and `runbooks/split-storage-classes`
  (131 KB) were searched, not read in full.
- The contributor design note the docs point to for external endpoints
  (`engdocs/design/beads-dolt-contract-redesign.md`) was not read.
