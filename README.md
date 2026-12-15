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

- **Accounts**: account resolution and switching (`bin/pi-acct`), the account decision
  (`bin/claude-for-pi`, which prints the account folder for each turn and starts
  nothing), environment hygiene, jCodeMunch MCP and the graphify skill.
  `install.sh` sets it up and gives pi a Claude startup model
  (`PI_HARNESS_DEFAULT_MODEL`, default `claude-acct/auto/claude-opus-5-5`) where
  `settings.json` has none. The `claude-acct` provider (`extensions/claude-acct.ts`) offers the same
  models on a named account: `claude-acct/<account>/<model>`, for example
  `claude-acct/work/claude-opus-5-5`. A session, a `spawn` child or a T3 delegation
  picks its account through the model name. `pi-acct run work` starts one pi session
  on the work account with the startup model, and `--model <id>` picks another model.
  Other arguments go to pi unchanged. `pi-acct set <name>` changes the account that
  `claude-acct/auto/` sessions use. limitswap never switches a named-account session
  to another account. A folder pinned to a different account refuses the model
  (exit 78).
  An account can be under its usage limit and still refuse a model. For example, a
  plan without usage credits refuses Fable with "requires usage credits". When that
  refusal comes before any output, `claude-acct` records the account and the model
  in `<agent dir>/model-access` and runs the same request again on another account.
  The record expires after one day (`PI_HARNESS_ACCESS_TTL`, in seconds).
  `claude-for-pi --model <id>` reads the record and skips an account that refuses the
  model. It takes an account that limitswap calls hot, but not one at 100%. A named
  account and a folder pinned to an account never move to another account. If no
  account can run the model, `claude-for-pi` exits 79, and `claude-acct` steps down
  `policy/model-fallback.tsv`, for example from Fable to Opus. The events of that
  request name the model that ran. To turn the fallback off, set
  `PI_HARNESS_MODEL_FALLBACK=off`. The request then fails with the reason.
  For T3 Code, `bin/pi-work` and `bin/pi-personal` run `pi-acct run work` and
  `pi-acct run personal`. T3 Code puts `--mode rpc` before its launch arguments, so
  the binary path of a T3 Code Pi instance must name one of these wrappers, not
  `pi-acct`.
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
  skills, the `env` block, hooks and plugins. pi runs your hooks on its own events.
  For this reason, setup sets `provider.disableAllHooks` in `claude-bridge.json`. The
  bridge's Claude Code process then does not run the hooks a second time.
  `bin/pi-setup` adds the core set to your own pi setup and changes nothing you
  already have. It records what it added, and
  `pi-setup undo` removes those items again, except the ones you changed since.
  `pi-setup doctor` runs the admission rule over the packages that you installed.
  `install.sh` is for the owner's set and is not needed for the core set.
  One limit, measured on the bridge: an MCP tool that `tool_search` loads can be
  called from your next message, not in the same answer. Set `"alwaysLoad": true` on a
  server in your Claude MCP configuration to declare its tools up front, or start pi with
  `ENABLE_TOOL_SEARCH=false` for all servers. The second costs prompt size (measured:
  50k to 91k tokens on the owner's servers).
- **Goodies**: `policy/goodies.json` splits the owner's other packages into opt-in
  goodies, for example `advisor`, `web`, `subagents`, `plan` and `lens`. `pi-setup list`
  shows them, and `pi-setup add web advisor` adds them the same add-only way as the core
  set. The undo is the same too. `pi-setup add owner` adds the whole owner profile. A
  goodie takes its pinned version from `policy/pi-packages.json`. You do not need a
  goodie for your Claude Code MCP servers (jCodeMunch, for example) or skills
  (graphify, docledger): the core set loads them from your Claude Code configuration. Two
  goodies come from this kit itself, loaded from its checkout as a local pi package:
  `guard` refuses a subagent `spawn` that names no model or thinking level, and
  `accounts` adds the `claude-acct` provider (Claude on one of your `~/.claude-<name>`
  logins). Lanes, dispatch and the Claude Code hook bridge stay with the owner's
  `install.sh`: lanes and dispatch need bd, and the core set already runs your hooks
  through pi-code.
- **Census and bench**: `census/measure.mjs` counts what happens in the pi sessions on
  this machine, and `bench/` compares pi with Claude Code on real fix commits. See
  `census/README.md`.
- **Lanes**: `bin/prepare` turns a brief into a lane in one step (the worktree from
  `bin/lane`, the poured steps, their stamps), or undoes all of it. `bin/dispatch` hands
  the lane to a builder under the brief/report protocol (`policy/BRIEF-TEMPLATE.md`).
  `lane rm <name> [project-issue]` runs the repo's
  `.pi/lane-done.sh <name> <project-issue> <file>...` (the mirror of
  `.pi/lane-setup.sh`) with the lane's brief/report/audit files before it removes the lane. If
  the hook fails, `lane rm` removes nothing.
- **The record**: a lane's state lives in `bd` (the beads CLI over dolt), read through
  `bin/lanes`, `bin/verdict`, `bin/record`, `bin/heartbeat` and `bin/parked`, which
  find the kit's database from any cwd. A bare `bd` means the orchestrated repo's own
  database. A separate auditor closes the audit gate of each lane. The gate is
  workflow control, not a security boundary. See "The gate is not a security
  boundary" in `docs/HUB.md`.
- **Model routing**: one table, `policy/spawn-tiers.tsv`, maps a task's shape to a
  model and a thinking level. `bin/dispatch` routes lanes by it, unless the brief
  overrides its row with a reason. `bin/lanes routes` scores the two against each
  other. Every session's policy restates the table. `extensions/spawn-guard.ts`
  refuses a `spawn` that does not name both a model and a thinking level. It also
  refuses a model that is not `claude-bridge/` or `claude-acct/`. A resumed child
  passes. Under T3 Code, T3 cannot show a `spawn` child in its side panel, so the
  guard refuses a top-level `spawn` that has no `cwd` and points the session at
  T3's `delegate_task`. It holds `delegate_task` to the same model and thinking rule.

Not included: wiring headroom into pi. If a measured pi session shows that tool
results over 2000 tokens make up more than 25% of input tokens, revisit this.

## Docs

- [`docs/HUB.md`](docs/HUB.md): the orchestrator's instructions. Start here.
- [`policy/ADMISSION.md`](policy/ADMISSION.md): the rule for adding a pi package, the
  owner of each tool and command, and the trial a new package must pass.

## Design history

The design specs, implementation plans, reviews and spike notes are no longer in the
tree. They are in git history at commit `a3def6b` under `docs/`. Some comments in the
code and tests cite "spec fact N", "spec section N", "review finding N" or the
"workspace spec". These comments refer to those files, for example:

```sh
git show a3def6b:docs/specs/2026-11-24-workspace-design.md
git ls-tree -r --name-only a3def6b docs
```

The workspace controller that `docs/HUB.md` mentions is designed there but not built.

## Verifying

- `bash test/smoke.sh --offline`: 27 checks, no API calls, gates every change. One of
  them is `test/unit/compose.test.sh`. It walks the whole Preparing and Dispatch
  procedure of `docs/HUB.md` from start to end. It uses the real binaries, with a stub
  in place of `pi`/`claude`. If the pieces stop fitting together, this check fails.
- `bash test/smoke.sh`: adds the live account, shared-store, billing-route, MCP and
  two-lane dispatch checks.

A skip counts against the denominator. The counts are the verdict, not the exit code.
