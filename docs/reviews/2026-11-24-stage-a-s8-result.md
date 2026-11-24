# Stage A (S8) result: PASS

Run: `~/my-dev/utils/pi-harness/.scratch-stage-a/embedded-20261124`. Mode: embedded (embedded). bd version 1.3.4 (Homebrew).
Start 2026-11-24T12:29:58Z, end 2026-11-24T20:30:40Z; wall 28843 s of 28800 s requested.
Writers: 5 plus one `bd ready` poller every 5 s. Pause between ops: 2-8 s. Retry cap: 5.

| Measure | Count |
|---|---|
| Lost writes | 0 of 17195 acknowledged writes checked against the export |
| Duplicated writes | 0 of 17195 |
| Issues in export vs acknowledged creates (+1 shared) | 3440 of 3440 (difference 0) |
| Ops that failed after all retries | 0 of 24845 ops |
| Failed attempts before a retry | 0 of 24845 attempts |
| ... of which lock-shaped (stderr contains "lock") | 0 of 0 |
| Heartbeats acknowledged, not verifiable from the export | 3439 |
| Poller reads acknowledged | 4211 |
| Longest silence between any two ops | 12 s (over 120 s means the machine slept or bd hung) |

Acknowledged ops per writer: hub 4211, w1 4140, w2 4122, w3 4092, w4 4128, w5 4152
Checked by op: claim 3439, close 3439, create 3439, heartbeat 3439, note 3439, shared 3439
