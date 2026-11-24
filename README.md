# pi-harness

Configuration kit for running [pi](https://pi.dev) on Claude subscriptions, with a
hub-and-spoke orchestrator over a shared on-disk workspace.

Built in three sub-projects:

1. **Baseline** — account resolution and switching, the `claude` shim, environment
   hygiene, jCodeMunch MCP, graphify skill.
   Spec: [`docs/specs/2026-11-12-pi-harness-baseline-design.md`](docs/specs/2026-11-12-pi-harness-baseline-design.md)
2. **Orchestrator kit** — `bin/lane`, `bin/dispatch`, the brief/report
   protocol. The hub's own instructions are [`docs/HUB.md`](docs/HUB.md).
   `lane rm <name> [project-issue]` runs the repo's `.pi/lane-done.sh <name> <project-issue> <file>...` (the mirror of `.pi/lane-setup.sh`) with the lane's brief/report/audit files before removing it; a failing hook removes nothing.
   Spec: [`docs/specs/2026-11-18-orchestrator-kit-design.md`](docs/specs/2026-11-18-orchestrator-kit-design.md)
   Shipped with **no verify+audit gate**: builders self-certified, so a
   `GREEN` row meant only "the builder said so". Superseded by sub-project
   4, below.
3. **Headroom** — excluded with a condition; see the baseline spec.
4. **Beads record** — moved a lane's state off the one-row-per-lane status
   file and `bin/board` and onto `bd` (the beads CLI over dolt): `bin/lanes`,
   `bin/verdict`, `bin/heartbeat`, `bin/parked`, and a real but
   non-security audit gate (see "The gate is not a security boundary" in
   `docs/HUB.md`, which this sub-project rewrote).
   Spec: [`docs/specs/2026-11-19-beads-record-design.md`](docs/specs/2026-11-19-beads-record-design.md)

5. **Model routing** — one table, `policy/spawn-tiers.tsv`, maps a task's
   shape to a model and a thinking level. `bin/dispatch` routes lanes by it
   unless the brief overrides its row with a reason (`bin/lanes routes`
   scores the two against each other),
   every session's policy restates it, and `extensions/spawn-guard.ts`
   refuses a `spawn` that names neither. `install.sh` also gives pi a Claude
   startup model (`PI_HARNESS_DEFAULT_MODEL`, default
   `claude-sdk/claude-opus-5-5`) where settings have none.

Measured groundwork: [`docs/2026-11-12-spike-findings.md`](docs/2026-11-12-spike-findings.md).

## Verifying

- `bash test/smoke.sh --offline` — 17 checks, no API calls, gates every change. One of
  them, `test/unit/compose.test.sh`, walks `docs/HUB.md`'s whole Preparing and Dispatch procedure
  end to end against the real binaries with a stub in place of `pi`/`claude`; it is the
  check that fails if the pieces stop fitting together.
- `bash test/smoke.sh` — adds the live account, shared-store, billing-route, MCP and
  two-lane dispatch checks.

A skip counts against the denominator. The exit code is not the verdict; the counts are.
