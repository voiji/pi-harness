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

## S12 re-read against the docs the owner pointed to, 2026-11-26

Tutorial 03 (`gc session peek`, `gc session logs`) and the exec session
provider reference. What they change, and what was checked:

- **Gas City could show the error, as screen text.** `gc session peek`
  on the stopped worker printed "Error: You've hit your 5-hour limit ·
  resets 8:10pm" (seen during the run, not credited in the table above).
- **It could not read that worker's transcript.** `gc session logs`
  answered: "no session_key and workdir fallback is ambiguous for pi
  work_dir". More than one pi session had used the rig directory, and gc
  finds a pi transcript by directory. It worked earlier on a rig with one
  session.
- **gc 1.5.1 did react, without saying why.** Supervisor log: three
  `idle-claim-nudge` attempts on the worker, after which the bead was
  open and unclaimed again. No event, and the session stayed `active`.
- **The docs describe limit handling that the installed release does not
  have.** Config reference, `work_ladder`: a seat refused twice with a
  rate limit "as its own transcript records them" is paced, restarted
  once on a fresh conversation, and reported as a `work.rate_limited`
  event; a spent usage quota raises one alert. Exec provider reference,
  `observe.v1`: before recycling a dead session gc reads its screen, and
  "a rate-limit screen quarantines it". In the 1.5.1 binary, `strings`
  finds 0 occurrences of `work.rate_limited`, `work_ladder`, `observe.v1`
  and `kill-object`, and `session_reconciler = "v2"` under `[daemon]` is
  warned about as an unknown field. 1.5.1 is the latest release
  (2026-10-24); the docs track a newer build.
- **The exec session provider is the spec's runtime seam (§4.7) as a
  supported interface**: a script gc calls per operation (start, stop,
  peek, nudge, metadata), with `gc runtime conformance` to check it. A
  kit-owned provider script is where reading pi's session file would go.

So S12 still fails on 1.5.1 as installed, but as a release lag and a
transcript-lookup problem, not as something Gas City has no answer to.
The text form remains: both of gc's mechanisms read a screen or a
transcript, and `docs/HUB.md` asks `limit_match` for the API's own error
object. Not done: building gc from HEAD and re-running S12; injecting a
limit (S12 has only been seen with a real one).

Correction to the S3 reading: Gas City's gate sweep does mail `human`
about the kit's open audit gates, hourly per gate ("Reminder — human gate
still open"): 16 mails in about 9 hours for two gates. The earlier "no
mail to human" was true only for the minutes that test ran. The gates
themselves were not changed.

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
