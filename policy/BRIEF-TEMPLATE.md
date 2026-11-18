# Lane: <lane-name>

Every `<...>` below is a placeholder the hub MUST replace. `brief_validate`
refuses a brief in which any required field still holds angle brackets, so
this template as shipped does not validate and cannot be dispatched — that is
deliberate, not a defect.

Both `Report:` and `Status:` are **absolute** paths, computed by the hub.
They have to be: `pi-actors`' `spawn` has no `env` argument, so nothing can be
handed to a builder as an environment variable, and the builder's cwd is the
lane worktree — a *sibling* of the repo, not the repo. A relative path written
here resolves against the wrong directory at both ends: the builder writes its
status where the board never looks, and the board's report cross-check tests a
path that was never relative to it.

- Objective: <one sentence. What this lane must make true.>
- Tier: mechanical
- Files in scope: <explicit paths. This bounds the lane and makes its diff reviewable.>
- Verify: <exact runnable command. Typecheck plus the tests you touched. Fast.>
- Report: <ABSOLUTE path, e.g. /abs/path/to/repo/docs/lanes/2026-11-18-auth-report.md>
- Status: <ABSOLUTE path, e.g. /abs/path/to/repo/lanes/auth.status>
- Account: <work|personal. Recorded for the trail; the lane's .lane-env decides.>
- Done means: <the Verify command's counts with denominators. Note: no auditor runs — see docs/HUB.md.>
- Do not run: the global gate (the hub runs it)

## Report shape

Write the narrative to the **`Report:`** path above, in this order:

1. **Seam surprises first** — what the code was actually like, versus what the brief assumed.
2. **What you measured**, with numbers.
3. **What you changed.**
4. **Verdicts verbatim**, with denominators. Never an exit code, never a notification.
5. **What you left undone**, and why.

## How you finish — do exactly this

Do NOT write the status file by hand, and do NOT answer the hub in prose.
Validation happens at the write boundary, so a hand-written line that is one
tab or one word off reaches the board as MALFORMED with no hint why.

1. Write your narrative to the **`Report:`** path. The board cross-checks that
   this file exists; a status line naming a report that is not there is
   reported as MISMATCH, never as a trusted green.
2. Source the status writer and call `status_write`. The task that dispatched
   you names `lib/status.sh` by absolute path. Pass the six fields, then the
   brief's **`Status:`** path as the 7th argument:

   ```sh
   . /abs/path/to/pi-harness/lib/status.sh
   status_write "<lane>" "<verdict>" "<counts>" "<Report: path>" "<model>" "<account>" "<Status: path>"
   ```

   - **`<verdict>`** is exactly one of `GREEN`, `RED`, `PARKED-LIMIT`, `LOST`.
     Nothing else is in the vocabulary — not `ok`, not `PASSED`, not `done`.
   - **`<counts>`** must match `^[0-9]+ of [0-9]+$` — the literal word `of`,
     with single spaces. **`43 of 43`** is valid. **`43/43`** is NOT, and
     neither is `43`, `all`, nor `exit 0`; `status_write` refuses any of those
     at the write boundary (non-zero exit, nothing written), so your lane
     shows up as **MISSING** on the board, not MALFORMED — check the exit
     code below rather than assume the row exists.
   - **`<Report: path>`** and **`<Status: path>`** are copied verbatim from the
     fields above. `status_write` refuses a relative 7th argument rather than
     resolving it against your cwd.
   - A non-zero exit from `status_write` means your line was rejected and
     nothing was written. Fix the field it names and call it again — do not
     fall back to writing the file yourself.

3. **Your entire reply to the hub is that one status line and nothing else.**
   The narrative is in the report file. The hub reads rows, not reports: it
   never opens a report for a lane whose row is green, and anything else you
   say costs the hub context it spent this whole kit avoiding.
