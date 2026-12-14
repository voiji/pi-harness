# Lane: <lane-name>

Every `<...>` below is a placeholder the hub MUST replace. `brief_validate`
refuses a brief in which any required field still holds angle brackets, so
this template as shipped does not validate and cannot be dispatched — that is
deliberate, not a defect.

`Report:` is an **absolute** path, computed by the hub. It has to be:
`pi-actors`' `spawn` has no `env` argument, so nothing can be handed to a
builder as an environment variable, and the builder's cwd is the lane
worktree — a *sibling* of the repo, not the repo. A relative path written
here resolves against the wrong directory: the board's report cross-check
tests a path that was never relative to it.

- Objective: <one sentence. What this lane must make true.>
- Tier: mechanical
- Tier reason: <only for `Tier: deep`, where it is required: why this lane needs Opus. Delete this line otherwise.>
- Model: <optional override of the tier's model, `claude-acct/<account>/<model>`, `auto` as the account to let limitswap pick. Needs `Thinking:` and `Model reason:` too. Delete all three lines to route by `Tier:`.>
- Thinking: <optional override: off|minimal|low|medium|high|xhigh|max.>
- Model reason: <required with an override: why the tier's row is wrong for this lane.>
- Files in scope: <explicit paths. This bounds the lane and makes its diff reviewable.>
- Verify: <exact runnable command. Typecheck plus the tests you touched. Fast.>
- Report: <ABSOLUTE path, e.g. /abs/path/to/repo/docs/lanes/2026-11-18-auth-report.md>
- Issue: <the beads issue id for this lane's step. The hub reads it from `bd mol pour --json`'s id_mapping.>
- Account: <work|personal. Recorded for the trail; the lane's .lane-env decides.>
- Authorized: <none, or a comma list from: push, network, install, service, outside-scope. Only what the owner decided. What it does not list, the builder does not do.>
- Done means: <the Verify command's counts with denominators. Note: a separate auditor checks the lane after you close — see "The audit gate" in docs/HUB.md.>
- Do not run: the global gate (the hub runs it)

## Report shape

Write the narrative to the **`Report:`** path above, in this order:

1. **Seam surprises first** — what the code was actually like, versus what the brief assumed.
2. **What you measured**, with numbers.
3. **What you changed.** Name each file that grew by more than a third, and
   why. The kit measures the size itself (`SIZE` on your issue); you do not
   state it.
4. **Verdicts verbatim**, with denominators. Never an exit code, never a notification.
5. **What you left undone**, and why.

## How you finish — do exactly this

End by running, from anywhere:

```
<kit>/bin/verdict <your actor> <Issue> GREEN "<n> of <m>" "<Report>"
```

`RED` takes the same shape. Counts must carry a denominator — `bin/verdict`
refuses `38` and refuses `38/38`, writing nothing. Your whole reply to the
hub is that one verdict line.

Do not heartbeat, and do not touch your issue's status directly: the kit
holds your lease for you.
