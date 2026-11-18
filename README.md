# pi-harness

Configuration kit for running [pi](https://pi.dev) on Claude subscriptions, with a
hub-and-spoke orchestrator over a shared on-disk workspace.

Built in three sub-projects:

1. **Baseline** — account resolution and switching, the `claude` shim, environment
   hygiene, jCodeMunch MCP, graphify skill.
   Spec: [`docs/specs/2026-11-12-pi-harness-baseline-design.md`](docs/specs/2026-11-12-pi-harness-baseline-design.md)
2. **Orchestrator kit** — `bin/lane`, `bin/dispatch`, `bin/board`, the brief/report
   protocol and the one-row-per-lane status contract. The hub's own instructions are
   [`docs/HUB.md`](docs/HUB.md).
   Spec: [`docs/specs/2026-11-18-orchestrator-kit-design.md`](docs/specs/2026-11-18-orchestrator-kit-design.md)
   **The spec's verify+audit gate (§4) is not implemented**: builders self-certify, so a
   `GREEN` row means "the builder said so", not that an independent auditor approved it.
   See the note at §4 and the section of the same name in `docs/HUB.md`.
3. **Headroom** — excluded with a condition; see the baseline spec.

Measured groundwork: [`docs/2026-11-12-spike-findings.md`](docs/2026-11-12-spike-findings.md).

## Verifying

- `bash test/smoke.sh --offline` — 14 checks, no API calls, gates every change. One of
  them, `test/unit/compose.test.sh`, walks `docs/HUB.md`'s whole Dispatching procedure
  end to end against the real binaries with a stub in place of `pi`/`claude`; it is the
  check that fails if the pieces stop fitting together.
- `bash test/smoke.sh` — adds the live account, shared-store, billing-route, MCP and
  two-lane dispatch checks.

A skip counts against the denominator. The exit code is not the verdict; the counts are.
