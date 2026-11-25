# Stage A (S8) result: PASS

Run: `~/my-dev/utils/pi-harness/.scratch-stage-a/server-20261124`. Mode: server (server). bd version 1.3.4 (Homebrew).
Start 2026-11-24T21:36:23Z, end 2026-11-25T05:36:48Z; wall 28825 s of 28800 s requested.
Writers: 5 plus one `bd ready` poller every 5 s. Pause between ops: 2-8 s. Retry cap: 5.

| Measure | Count |
|---|---|
| Lost writes | 0 of 22915 acknowledged writes checked against the export |
| Duplicated writes | 0 of 22915 |
| Issues in export vs acknowledged creates (+1 shared) | 4584 of 4584 (difference 0) |
| Ops that failed after all retries | 0 of 33037 ops |
| Failed attempts before a retry | 0 of 33037 attempts |
| ... of which lock-shaped (stderr contains "lock") | 0 of 0 |
| Heartbeats acknowledged, not verifiable from the export | 4583 |
| Poller reads acknowledged | 5539 |
| Longest silence between any two ops | 9 s (over 120 s means the machine slept or bd hung) |

Acknowledged ops per writer: hub 5539, w1 5490, w2 5502, w3 5520, w4 5514, w5 5472
Checked by op: claim 4583, close 4583, create 4583, heartbeat 4583, note 4583, shared 4583
