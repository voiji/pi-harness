# Workspace spike Stage C: Gas City as the runtime

Measured 2026-11-25 and 2026-11-26. Ticket ph-mb1g. Gas City 1.5.1, bd
1.3.4, spike city `~/my-dev/utils/gc-spike/city` with two rigs
(`hello-world`, `hello-2`), route A (a store per rig). Each criterion was
run once, on throwaway work, not on the six real lanes the spec's setup
names.

| | Criterion | Result | What was seen |
|---|---|---|---|
| S1 | gc launches a pi builder | PASS, 1 of 1 | Stage B |
| S2 | the lane's pinned account is the one used, both accounts | PASS, 2 of 2 | `.lane-env` in each rig root; the worker's `claude` process had `CLAUDE_CONFIG_DIR=~/.claude-work` in one rig and `~/.claude-personal` in the other (read from the live processes) |
| S3 | the kit's lane and audit gate, state in the record | PASS as a mechanism, 1 lane of 1 | see the S3 reading; a store per rig, not one database |
| S4 | controller killed mid-step: session adopted, 0 double dispatches | PASS, 1 of 1 | `kill -9` of the supervisor; launchd had a new one within 10 s; the same session finished the step; the step's log file had 1 line |
| S5 | builder killed mid-step: found within a tick, re-dispatched once | PASS, differently, 1 of 1 | tmux session killed; gc showed it `asleep` at 11 s and had restarted **the same session** by 46 s; it finished the step at 200 s; log file 1 line. The step was never released, no `LOST` was written and no round was counted |
| S6 | suspending one rig stops dispatch there; resume loses nothing | PASS, 1 of 1 | suspended rig: bead stayed open and no session started for 71 s while the other rig's bead was claimed and closed; after resume it was claimed at 62 s and closed at 94 s |
| S11 | a shell process delivers a message into a live pi session | PASS, 1 of 1 | `gc session nudge` from a shell; a random token unknown to the session arrived and was written to a file. Delivery is queued, not live ("live delivery is unsupported for pi"); it arrived within 150 s, not timed more finely |
| S12 | the runtime hands back the API error of a session ended by a limit | **FAIL** | not injected: a worker hit the account's real 5-hour limit. Gas City listed the session as `active` for 8 hours, with no error in its events and the bead left unclaimed. The error exists only in pi's own session file (`stopReason: "error"`, `errorMessage: "You've hit your 5-hour limit · resets 8:10pm (Europe/Warsaw)"`), as a string, not as the API's error object |

A first S5 attempt killed nothing (wrong tmux socket; gc uses `tmux -L
city`) and is not counted.

## Against the decision rule

The spec adopts Gas City only if S1 to S6, S11 and S12 all pass. **S12
fails, so by the rule as written Gas City is not adopted** and the
criteria are to be run over herdr with a minimal tick.

Two things the owner should weigh before applying it:

- The S12 gap may not be the runtime's. The error is in pi's session
  file whichever runtime starts pi, so a small reader of that file would
  serve Gas City and herdr alike. Not checked: whether herdr surfaces it.
- What S12 does show is that Gas City cannot tell a limit-stopped
  session from a working one, so the kit would need its own check
  (read the session file, or a lease) or a lane stalls unseen. That
  held a bead for 8 hours here.

## Also measured

- **Idle is not zero model turns (U5).** With no work, the city's `bd.dog`
  housekeeping agent started a pi session about every 4 hours, on the
  startup model (Opus 5.5): $0.41 and $0.40. The always-on mayor had been
  removed. Non-model orders fired 2,648 times in 8.5 hours.
- **Workers run on pi's startup model.** No tier routing through gc.
- **Claim to start.** From sling to claim took 45 to 70 s each time.

## Not run

Two lanes at once; a RED verdict and a second round; the six real lanes;
`claude` as a fallback provider (gc's readiness check failed on it in
Stage B); herdr.
