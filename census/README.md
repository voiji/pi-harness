# Session census and bench

## Census

`census/measure.mjs` reads pi session files and prints one table per project. It writes nothing.

```
node census/measure.mjs [sessionsDir]
```

The default directory is `~/.pi/agent/sessions`. The script also reads the pi-actors child sessions under `~/.pi/agent/actors/trees/*/sessions`. It reads the transport route log at `$PI_CLAUDE_SDK_DEBUG` too, with `~/.pi/agent/claude-sdk-routes.log` as the default.

The census counts failed edits and writes, compactions, re-reads after a compaction, blind writes, and transport routes. Compare a new run with `census/2026-12-07-baseline.txt`.

Two parked items wait on this census:

- ph-2utw (change-notes): if stale-file blocks pass 2% of edit and write calls, it comes back.
- ph-of2k (compact-restore): if the census counts 10 or more compactions with a re-read rate above 30%, it comes back.

If you change a package, run the census before and after. The cache-read share must stay within 2 points, and the route must be `live` from the second turn on.

## Bench

`bench/` compares pi and Claude Code on real fix commits. Each folder under `bench/checks/` is one task. A task holds the prompt, a hidden test taken from the fix, and a grade script.

```
bench/run.sh <task> <claude|pi> <rep>
python3 -I bench/table.py bench
```

`run.sh` copies `bench/<BASE_DIR>` into `bench/runs/<task>-<tool>-<rep>/repo`, runs one headless session, and grades only the committed work on a copy. The base trees and the runs are not in git. To rebuild a base, clone the source repository at `BASE_SHA` from the task's `task.env`, with no remote, into `bench/<BASE_DIR>`. Then make sure that the hidden test fails on the base and passes at `FIX`.

The task files do not name the source repository of each base. When you next rebuild a base, record it in `task.env` as `REPO=`.

`bench/table-2026-12-08.txt` and `bench/table-2026-12-09-p2.txt` hold the results of the two rounds that the 2026-12-10 post reports.
