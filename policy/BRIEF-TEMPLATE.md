# Lane: <lane-name>

- Objective: <one sentence. What this lane must make true.>
- Tier: mechanical
- Files in scope: <explicit paths. This bounds the lane and makes its diff reviewable.>
- Verify: <exact runnable command. Typecheck plus the tests you touched. Fast.>
- Report: docs/lanes/<date>-<lane>-report.md
- Account: <work|personal. Recorded for the trail; the lane's .lane-env decides.>
- Done means: the Verify command's counts with denominators, plus auditor approval.
- Do not run: the global gate (the hub runs it)

## Report shape

Write the narrative to the Report path above, in this order:

1. **Seam surprises first** — what the code was actually like, versus what the brief assumed.
2. **What you measured**, with numbers.
3. **What you changed.**
4. **Verdicts verbatim**, with denominators. Never an exit code, never a notification.
5. **What you left undone**, and why.

## Your answer to the hub

One line, and nothing else — your status line. The narrative goes in the
report file. The hub reads rows, not reports.
