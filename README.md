# pi-harness

Configuration kit for running [pi](https://pi.dev) on Claude subscriptions, with a
hub-and-spoke orchestrator over a shared on-disk workspace.

Built in three sub-projects:

1. **Baseline** — account resolution and switching, the `claude` shim, environment
   hygiene, jCodeMunch MCP, graphify skill.
   Spec: [`docs/specs/2026-11-12-pi-harness-baseline-design.md`](docs/specs/2026-11-12-pi-harness-baseline-design.md)
2. **Orchestrator kit** — `lane.sh`, brief/report protocol, `pi-actors` dispatch,
   `pi-verified-goal` gates. Not yet specified.
3. **Headroom** — excluded with a condition; see the baseline spec.

Measured groundwork: [`docs/2026-11-12-spike-findings.md`](docs/2026-11-12-spike-findings.md).

## Verifying

- `bash test/smoke.sh --offline` — 11 checks, no API calls, gates every change.
- `bash test/smoke.sh` — adds the live account, shared-store, billing-route, MCP and
  two-lane dispatch checks.

A skip counts against the denominator. The exit code is not the verdict; the counts are.
