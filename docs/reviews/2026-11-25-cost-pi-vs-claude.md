# Cost of one issue: pi (this kit) against `rclaude-personal`

Date: 2026-11-25. Ticket: ph-ocki. **One run per side: an anecdote, not a
rate.**

## Result

Both solved the issue. pi cost **$0.345**, Claude Code **$0.552**
(list-price equivalent; both ran on the personal subscription). pi was
37% cheaper; Claude Code cost 1.6 times as much.

| | pi (child agent) | `rclaude-personal -p` |
|---|---|---|
| Cost, as each tool reported it | $0.3451 | $0.5521 |
| Model calls | 15 | 15 |
| Tool calls | 14, all bash | 14, all Bash |
| Input tokens (uncached) | 30 | 30 |
| Output tokens | 5,724 | 8,820 (2,861 thinking) |
| Cache write (1 h) | 53,233 | 90,471 |
| Cache read | 749,171 | 1,018,309 |
| Context on the first call | 37,608 | 54,662 |
| Wall time | 210 s | 273 s |

Both tools price with the same rates (Sonnet 5.5: $2 in, $10 out, $4
cache write at 1 h, $0.10 cache read, per million), checked by
recomputing each total from its tokens. Claude Code's total includes
$0.0002 of Haiku.

Where the $0.207 gap is:

| Part | pi | Claude Code | Gap |
|---|---|---|---|
| Cache write | $0.213 | $0.362 | $0.149 (72%) |
| Output | $0.057 | $0.088 | $0.031 (15%) |
| Cache read | $0.075 | $0.102 | $0.027 (13%) |

The largest single part is the starting context: Claude Code's first call
carried 17,054 more tokens than pi's (the profile's 22 plugins, hooks and
tool list), written to cache once and re-read on each of the 14 later
calls. The rest of the cache-write gap is content the session added as it
worked, which this test does not attribute.

## What each produced

Checked by the hub in each worktree, not taken from the agents' reports.

| | pi | Claude Code |
|---|---|---|
| `bun run verify` | 154 of 154 files, 1,460 passed, 3 todo | 154 of 154 files, 1,460 passed, 3 todo |
| Hub's own acceptance test (only `voice` unserved at 30 s, nothing needed) | 1 of 1 | 1 of 1 |
| `fits` / `lengthOf` / `guide.ts` changed | 0 lines | 0 lines |
| Commit | `fd96873` on `lane/cost-pi` | `d987670` on `lane/cost-claude` |
| Diff | 5 files, +55 -13 | 5 files, +83 -13 |
| New Blocks | 4 (one serves back and hips) | 5 (one per Category) |
| Lint warnings (baseline 50) | 50 | 51 (`block-library.ts` is 306 lines; limit 300) |

Both put the new Blocks after the foot Blocks, for the same reason: the
Guide proposes the first Block that fits, so an earlier position changed
existing proposals. Both left the slice 9b plan text unchanged. The
wording of the new Blocks is unreviewed on both sides.

## Setup

- Issue: roosty's Guide has no Block short enough for a "Half a minute"
  break in five Categories; deferred in the slice 9b plan and pinned in
  `src/domain/library-facts.test.ts`. roosty has no issue tracker, so the
  issue was taken from that plan.
- Two worktrees off roosty `66d9fe6`, both made by `lane new`,
  dependencies installed, baseline `bun run verify` green before either
  started.
- Identical prompt (`.scratch-cost/task.md`, 1,283 bytes), same model and
  effort (`claude-sonnet-5-5`, medium), same account (personal).
- pi: `spawn` child `cost-pi-2`; usage summed from its session file.
- Claude Code: `rclaude-personal -p ... --output-format json`; usage from
  the result and cross-checked against its transcript (15 calls).
- Started 5 s apart at 06:59Z on an idle machine, in parallel.

## What this does not show

- **Variance.** One run each. Output tokens differ by 3,096 and that can
  be the run, not the tool: Claude Code's first placement broke 12 Guide
  tests and it had to redo it.
- **Other models, larger tasks.** Sonnet 5.5 only (`rclaude-personal`
  defaults to Opus), on a task of 14 tool calls. The fixed starting
  context matters less as a task grows.
- **Each tool was run as configured**, so the comparison is of the two
  setups, not of pi and Claude Code bare: `rclaude-personal` goes through
  the headroom proxy and loads 22 plugins; pi loads the kit's prompt and
  extensions.
- **Interactive use.** Claude Code ran headless (`-p`); pi ran as a child
  agent, not as a root session.

## The first attempt

At 01:07Z the Claude Code side did not start the work: the personal
account was at 97% of its 5-hour window and the profile's powernap rule
told it to pause. It used 4 turns and **$0.222** to write a checkpoint and
stop. The pi side was stopped a minute in and its edits discarded, so that
both would run under one condition; neither is in the table above. That
$0.222 is roughly what a Claude Code session in this profile costs before
it has done anything.

Left in place: the two worktrees and their unmerged branches in
`~/my-dev/apps/`, and the declined run's checkpoint and paused-session
entry under `~/.claude-personal/powernap/`.
