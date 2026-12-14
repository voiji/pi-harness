# pi-harness

Configuration kit for running [pi](https://pi.dev) on Claude subscriptions, with a
hub-and-spoke orchestrator over a shared on-disk workspace.

## Install

One command gives you pi with the core set (below):

```sh
curl -fsSL https://raw.githubusercontent.com/voiji/pi-harness/main/bootstrap.sh | bash
```

`bootstrap.sh` needs curl, tar and python3. If pi is missing, it runs pi's own
installer. It puts this kit in `~/.local/share/pi-harness`, runs `pi-setup core`, starts
pi once to download the packages, and runs `pi-setup doctor`. The bridge uses Claude
Code's login: if you have not logged in, run `claude auth login`. To take it back, run
`~/.local/share/pi-harness/bin/pi-setup undo` and delete that folder.

## What is in it

- **Accounts** — account resolution and switching (`bin/pi-acct`), the account decision
  (`bin/claude-for-pi`, which prints the account folder for each turn and starts
  nothing), environment hygiene, jCodeMunch MCP and the graphify skill.
  `install.sh` sets it up and gives pi a Claude startup model
  (`PI_HARNESS_DEFAULT_MODEL`, default `claude-acct/auto/claude-opus-5-5`) where settings
  have none. The `claude-acct` provider (`extensions/claude-acct.ts`) offers the same
  models on a named account: `claude-acct/<account>/<model>`, for example
  `claude-acct/work/claude-opus-5-5`. A session, a `spawn` child or a T3 delegation
  picks its account through the model name. `pi-acct run work` starts one pi session
  on the work account with the startup model, and `--model <id>` picks another model.
  Other arguments go to pi unchanged. `pi-acct set <name>` changes the account that
  `claude-acct/auto/` sessions use. limitswap never switches a named-account session
  to another account. A folder pinned to a different account refuses the model
  (exit 78).
- **Packages**: `policy/pi-packages.json` lists the pi packages that this kit uses,
  each at an exact version. `install.sh` merges the list into `settings.json`. A
  listed package replaces the same package there, and packages you added stay. If no
  advisor model is set, `install.sh` sets one. pi installs a missing package on its
  next start. `bin/pi-packages-check` compares the list with the live agent dir and
  prints one line per drift. Each schema load of `tool_search` changes the tool hash,
  so the check also reports `tool_search` as a drift.
- **Core set**: `policy/pi-packages.core.json` is the smaller set for a daily `claude`
  user. Its transport is `pi-claude-bridge`, from the owner's fork: release 0.13.3 plus
  two open upstream pull requests,
  [#316](https://github.com/elidickinson/pi-claude-bridge/pull/316) (the Claude account
  per request) and [#317](https://github.com/elidickinson/pi-claude-bridge/pull/317)
  (Claude Code hooks off inside the bridge). pi clones it from git at one pinned commit.
  If you already have `npm:pi-claude-bridge`, setup keeps yours. When a release has both
  pull requests, `test/online/bridge-fork.sh` fails, and the set goes back to npm.
  The core set adds the pi-code parts that read your
  Claude Code files: CLAUDE.md `@imports`, `.claude/rules`, MCP servers, commands,
  skills, the `env` block, hooks and plugins. pi runs your hooks on its own events, so
  setup sets `provider.disableAllHooks` in `claude-bridge.json`, and the bridge's
  Claude Code process does not run them a second time. `bin/pi-setup` adds it to your own pi setup and
  changes nothing you already have. It records what it added, and
  `pi-setup undo` removes those items again, except the ones you changed since.
  `pi-setup doctor` runs the admission rule over the packages you have installed.
  `install.sh` is for the owner's set and is not needed for the core set.
  One limit, measured on the bridge: an MCP tool that `tool_search` loads can be
  called from your next message, not in the same answer. Set `"alwaysLoad": true` on a
  server in your Claude MCP config to declare its tools up front, or start pi with
  `ENABLE_TOOL_SEARCH=false` for all servers. The second costs prompt size (measured:
  50k to 91k tokens on the owner's servers).
- **Goodies**: `policy/goodies.json` splits the owner's other packages into opt-in
  goodies, for example `advisor`, `web`, `subagents`, `plan` and `lens`. `pi-setup list`
  shows them, and `pi-setup add web advisor` adds them the same add-only way as the core
  set. The undo is the same too. `pi-setup add owner` adds the whole owner profile. A
  goodie takes its pinned version from `policy/pi-packages.json`. You do not need a
  goodie for your Claude Code MCP servers (jCodeMunch, for example) or skills
  (graphify, docledger): the core set loads them from your Claude Code config. Two
  goodies come from this kit itself, loaded from its checkout as a local pi package:
  `guard` refuses a subagent `spawn` that names no model or thinking level, and
  `accounts` adds the `claude-acct` provider (Claude on one of your `~/.claude-<name>`
  logins). Lanes, dispatch and the Claude Code hook bridge stay with the owner's
  `install.sh`: lanes and dispatch need bd, and the core set already runs your hooks
  through pi-code.
- **Census and bench**: `census/measure.mjs` counts what happens in the pi sessions on
  this machine, and `bench/` compares pi with Claude Code on real fix commits. See
  `census/README.md`.
- **Lanes** — `bin/prepare` turns a brief into a lane in one step (the worktree from
  `bin/lane`, the poured steps, their stamps), or undoes all of it. `bin/dispatch` hands
  the lane to a builder under the brief/report protocol (`policy/BRIEF-TEMPLATE.md`).
  `lane rm <name> [project-issue]` runs the repo's
  `.pi/lane-done.sh <name> <project-issue> <file>...` (the mirror of
  `.pi/lane-setup.sh`) with the lane's brief/report/audit files before removing it; a
  failing hook removes nothing.
- **The record** — a lane's state lives in `bd` (the beads CLI over dolt), read through
  `bin/lanes`, `bin/verdict`, `bin/record`, `bin/heartbeat` and `bin/parked`, which
  find the kit's database from any cwd. A bare `bd` means the orchestrated repo's own
  database. A separate auditor
  closes each lane's audit gate; it is workflow control, not a security boundary (see
  "The gate is not a security boundary" in `docs/HUB.md`).
- **Model routing** — one table, `policy/spawn-tiers.tsv`, maps a task's shape to a
  model and a thinking level. `bin/dispatch` routes lanes by it, unless the brief
  overrides its row with a reason. `bin/lanes routes` scores the two against each
  other. Every session's policy restates the table. `extensions/spawn-guard.ts`
  refuses a `spawn` that does not name both a model and a thinking level. It also
  refuses a model that is not `claude-bridge/` or `claude-acct/`. A resumed child
  passes.

Not included: wiring headroom into pi. Revisit when a measured pi session shows tool
results over 2000 tokens making up more than 25% of input tokens.

## Docs

- [`docs/HUB.md`](docs/HUB.md) — the orchestrator's instructions; start here.
- [`policy/ADMISSION.md`](policy/ADMISSION.md): the rule for adding a pi package, the
  owner of each tool and command, and the trial a new package must pass.

## Design history

The design specs, implementation plans, reviews and spike notes were removed from the
tree; they are in git history at commit `a3def6b` under `docs/`. Comments in the code
and tests that cite "spec fact N", "spec section N", "review finding N" or the
"workspace spec" refer to those files, for example:

```sh
git show a3def6b:docs/specs/2026-11-24-workspace-design.md
git ls-tree -r --name-only a3def6b docs
```

The workspace controller that `docs/HUB.md` mentions is designed there but not built.

## Verifying

- `bash test/smoke.sh --offline`: 27 checks, no API calls, gates every change. One of
  them, `test/unit/compose.test.sh`, walks `docs/HUB.md`'s whole Preparing and Dispatch procedure
  end to end against the real binaries with a stub in place of `pi`/`claude`; it is the
  check that fails if the pieces stop fitting together.
- `bash test/smoke.sh` — adds the live account, shared-store, billing-route, MCP and
  two-lane dispatch checks.

A skip counts against the denominator. The exit code is not the verdict; the counts are.
