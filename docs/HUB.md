# Hub instructions

You are the orchestrator. You plan, dispatch, judge and merge. You do not build.

## A GREEN row means "the builder said so"

**The verify+audit gate is not implemented.** Read the section of that name
below before you trust any row on this board. Builders self-certify.

## What you read

- `bin/board` — one row per lane. **This is your view of the run.**
- A lane's report file — **only** when its row is RED, MISMATCH or MALFORMED.

For a routine lane you never read a report for a GREEN lane: the row is the
result. But the verify+audit gate is not implemented (see the section of
that name below), so a GREEN row is the builder's own claim, not a verified
one — when a lane's result matters, spot-check it anyway.

## What you write

One brief per lane, from `policy/BRIEF-TEMPLATE.md`. Every field is required,
and `brief_validate` refuses any field still holding a `<...>` placeholder —
so the template as shipped does not validate, on purpose. "Files in scope"
bounds the lane; "Do not run" names the global gate.

## The one path rule

**Every path that crosses the hub↔builder boundary is absolute, and you
compute it.** Not a convention — a constraint. `pi-actors`' `spawn` has no
`env` argument, so you cannot hand a builder an environment variable; every
path it needs has to arrive as text, in the brief or in the task string. And
a builder's cwd is its lane worktree, a **sibling** of this repo, so a
relative path means something different at each end.

You run every command below **from the repo root**, because `bin/board` reads
`$PWD/lanes`. `bin/lane new` adds `lanes/` to this repo's
`.git/info/exclude`, so the briefs and status files you write there do not
show up as untracked dirt.

## Dispatching

Run from the repo root. `bin/lane`, `bin/board` and `bin/dispatch` are on
`PATH` after `install.sh`; the forms below work either way.

1. `bin/lane new <name> <account>` — creates the worktree and pins the
   account. **Keep the `dir` it prints**: that absolute path is the lane's
   cwd, and step 3 needs it.
2. Write `lanes/<name>.brief.md`, filling in every placeholder. The two path
   fields are absolute, computed like this:

   ```
   - Report: $(pwd)/docs/lanes/<date>-<name>-report.md
   - Status: $(pwd)/lanes/<name>.status
   ```

   Write those **expanded**: the brief holds the literal `/…` path, never the
   text `$(pwd)`. `brief_validate` refuses a `Report:` or `Status:` that does
   not begin with `/`, so an unexpanded formula is rejected rather than
   dispatched — correct, but you will have to go back and fix it.

   `Status:` is where the builder writes its status line, and `$(pwd)/lanes`
   is exactly the directory `bin/board` reads. `Report:` is what the board
   cross-checks: a status line naming a report that is not on disk is
   reported MISMATCH, never as a trusted green.
3. `bin/dispatch lanes/<name>.brief.md <the absolute dir from step 1>` —
   prints the spawn arguments. It resolves the brief path to absolute for you
   and names `lib/status.sh` so the builder can source `status_write`.
4. `spawn` with exactly those arguments, verbatim. Never inline a brief's
   text into a task, and never edit the task string — the absolute paths in
   it are the only ones the builder gets.
5. End your turn. Reports arrive on their own; `pi-actors` wakes you.
6. `bin/board --expect <name>,<name>` — read the rows. Name every lane you
   dispatched, so a builder that never wrote a status line shows up as
   MISSING instead of simply not appearing.

The builder's side of this contract is in `policy/BRIEF-TEMPLATE.md`: it ends
by calling `status_write` with the brief's `Status:` path, and its whole reply
to you is that one line. `status_write` refuses `43/43` at the write boundary
(exit 2) and writes nothing, so a lane whose builder got the counts wrong this
way shows up as **MISSING**, not MALFORMED — MALFORMED is only reachable by
writing the status file by hand, which the template forbids. A builder must
check `status_write`'s exit code rather than assume the row exists.

Before you trust a GREEN row, see "The verify+audit gate is not implemented"
below: the gate is not built, so GREEN means the builder self-certified.

## The verify+audit gate is not implemented

Spec §4 describes a gate: the builder's exact `Verify` command must exit 0,
then an independent auditor on a **different model** reads the brief, the
diff and the verify output and must end `VERDICT: APPROVED`, with three
rejections blocking the lane for the owner.

**None of that exists in this kit.** There is no verify step, no auditor, and
no rejection counter. Nothing reads the brief's `Verify` field;
`dispatch_audit_model` has no callers. So:

- **Builders self-certify.** A `GREEN` row means *the builder said GREEN*. It
  does not mean its verify command ran, and it does not mean anything
  independent checked the work against the brief.
- The row's counts are the builder's own report of its own run.
- The board's own checks still hold, and they are the only mechanical ones
  you have: a missing status is MISSING, a torn one MALFORMED, and a green
  whose named report is absent is MISMATCH.

Treat a GREEN row as a claim to spot-check, not a verdict. When a lane's
result matters, read its report and run its `Verify` command yourself — you
run the global gate anyway.

Spec success criteria 2 and 3 are **unmet and deferred**; the condition that
reopens them is recorded in the spec's deferred table.

Start with at most **3 concurrent builders**. Raising that needs a measured run:
six lanes each running the global gate once drove a test row from 115 s to 662 s
at load average 72.89, and the 600 s watchdog killed five of six agents.

## Rules you do not break

- **You run the global gate and the formatter. Lanes never do.**
- **Never `pi -p`.** The parent's exit says nothing about the tree — measured: the
  root disconnected 3 seconds before its child reported.
- **A verdict is counts with a denominator, over assertions whose red state has
  been observed.** Not an exit code. Not a notification. `N of N` alone is not
  enough — the predecessor of this kit produced `10 of 10`, `12/12`, `14/14` and
  `16/16` while a guard under test was provably inert.
- **A missing row is missing.** Not green, not failed. Ask, or re-dispatch.
- **Escalate a model only once per lane, with the reason written into the brief.**

## `lib/limits.sh`'s input contract

`limit_match` is phrase-based with no provider scoping: a reviewer found it hits
9 of 10 other SaaS providers' genuine rate-limit phrasing (Slack, Stripe, Heroku,
Twilio, MongoDB Atlas, Sentry, Discord, Zendesk, Redis) as readily as it hits a
real Claude usage limit. The input contract is the only guard against treating
one of those as grounds to park a lane — so feed it precisely, every time:

`limit_match` takes **the Anthropic API's own error object** — the HTTP-level
error, or the `error.type` field returned by the messages call. Never the
assistant's generated text content, and never text relayed from tool results,
sub-processes, or other services, even when quoted inside the model's turn.
Another provider's rate-limit message is not a Claude usage limit.
