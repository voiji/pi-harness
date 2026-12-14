# Pi package admission

This file is the rule for adding a pi package to `policy/pi-packages.json`. It also
lists who owns each surface today and the trial that a new package must pass.

## Why there is a rule

In the owner's set, pi reaches the model through `pi-claude-subscription`. That package
runs Claude Code as a child process. It reuses the live process only while three things
match: the system prompt, a hash of the declared tools, and the message chain. In the core
set (`policy/pi-packages.core.json`), `pi-claude-bridge` does the same job. The core set
takes it from the owner's fork, a git package, and the scan reads it from pi's git folder. It re-sends the
conversation uncached when pi's prompt or tool set changes. A package that changes the
system prompt or the tool set breaks the prompt cache (the stored prefix that makes the
next request cheap). Two packages that own the same tool or command conflict in silence.

## The rule

There is one owner per tool name, slash command, hook family and injection channel. An
injection channel is a way to add text to a request. Before you adopt a package, make
sure that a search of its source finds none of these six signals:

1. A tool or command that already has an owner.
2. A returned `systemPrompt`.
3. A call to `setActiveTools`.
4. A `context` or `context_with_system` handler.
5. A direct pi-ai `complete` call.
6. A write to `systemPromptOptions` (`customPrompt` or `sections`): an assignment, a
   `delete`, or a local bound to the options or their `sections` object.

The source of the rule is `docs/research/2026-12-07-strategy.md` in pi-cc-patterns,
section "Admission rule".

## Owners

The table matches the manifests on 2026-12-11.

| Surface | Owner |
|---|---|
| `read`, `bash`, `grep`, `find`, `ls` tools | pi-pretty |
| `edit`, `write`, compaction, codemode, MCP | pi core |
| Edit guard, `/lens-*` commands | pi-lens |
| Subagents (`spawn`, `send`, `stop` tools, `/actors`) | pi-actors, with `extensions/spawn-guard.ts` |
| `/goal` and the goal and task tools | pi-goal-x |
| System prompt | pi-claude-subscription for `claude-sdk` models. `extensions/claude-acct.ts` for `claude-acct` models, through the package's own `applyClaudePrompt`, so the text is the same |
| System prompt sections | `@cc-mem/pi` (memory index), ponytail (`ponytail` section) |
| Request transforms (`context` handlers) | pi-actors, pi-lens, pi-goal-x, and no others |
| Claude Code hooks | `extensions/cc-hooks.ts` in the owner's set. In the core set, the Claude Code child of `pi-claude-bridge` runs the user's `~/.claude/settings.json` hooks, except on tool events, until pi-code's hooks part joins with the fork's `provider.disableAllHooks` (PR #317, ticket ph-w3rs.9) |
| Claude Code config: CLAUDE.md `@imports` and other memory files, `.claude/rules`, Claude MCP servers, commands, skills, settings `env` and flags | pi-code leaf files, core set only |
| Web search and fetch (`web_search`, `fetch_content`, `source_check`, `get_search_content`, `web_enable`, `/search`, `/websearch`, `/curator`, `/google-account`) | pi-web-access |
| `question` tool, `/rewind`, `/context`, `ultrathink` | pi-code leaf files |
| Memory tools (`memory_list`, `memory_write`, `memory_edit`, `memory_delete`) | `@cc-mem/pi` |
| `advisor` tool, `/advisor` | `@moguw/pi-advisor` |
| Plan mode (`enter_plan_mode`, `exit_plan_mode`, `write_plan`, `plan_step_done`, `/plan`, `/plan-approve-fresh`) | `@pify/plan-mode` |
| Background jobs (`bg_run`, `bg_status`, `bg_kill`, `/bg`) | pi-background |
| `/ponytail` and its five sub-commands | ponytail |
| `/recap`, `/usage`, tab status | pi-extensions leaf files |
| `/fff-health`, `/fff-rescan` | pi-pretty |

## Known exceptions

`policy/pi-admission-exceptions.tsv` lists every signal hit that the kit accepts. Each
row names the package, the signal and a reason. The reason says what the code does and
what lets the row go. pi-actors, pi-lens and pi-goal-x keep their `context` handlers
from before the rule. pi-claude-subscription owns the system prompt by design.
pi-web-access and `@moguw/pi-advisor` came in after the rule, but their source calls
`setActiveTools` and pi-ai `complete`. Their rows say so.

## The gate

`test/unit/admission.test.sh` runs the rule on this machine for three sets: the owner's
set, the core set, and the two composed (`admission_compose` in `lib/admission.sh`).
The composed set is what a user gets who installs the core set on top of the owner's
goodies. All three share one exceptions file, and a row is stale only when no set uses it.
The goodies in `policy/goodies.json` take their entries from the owner's set, so any mix
of the core set and goodies is a part of the composed set. Signal 1 (two packages own one
tool or command) cannot appear in a part when it is absent from the whole.
The test reads every package from `<agent dir>/npm/node_modules/<name>`. It fails on a hit that has no
row in the exceptions file, and on a row that matches no hit. Signal 1 hits show as
`duplicate-tool:<name>` or `duplicate-command:<name>`. If a package is not
installed, the test prints a NOTE line and skips that package. For pi-code and
pi-extensions, it reads only the files in the `extensions` filter and the files that
they import with a relative path.

The gate cannot catch these things:

- A tool or command name that the code computes. The test prints each one as a NOTE
  line. Today these are the dynamic tools of pi-lens, one tool of pi-pretty, and the
  `/goal` command family of pi-goal-x.
- A clash with a tool of pi core or of the kit's own extensions. Signal 1 compares only
  the manifest packages with each other.
- A write to `systemPromptOptions` through a helper that gets the options as an
  argument under another name. Signal 6 sees only writes that name
  `systemPromptOptions` or a local bound to it.
- A call in a bundled `dist` file, where the import of pi-ai and the call can sit far
  apart. The test pairs them per file, so it can flag a `complete` method of another
  object in the same bundle.
- Code in a dependency of the package, for example `@cc-mem/core`.
- A hook family that two packages share. The rule names hook families, but the test
  checks only the six signals.
- An indirect form of a signal. Examples are a `setActiveTools` that the code calls
  through another name, `pi.on(SOME_CONST, ...)`, and a `systemPrompt` set on an
  object that the code returns later.

## Trial steps for a new package

Do these steps in order. Do not install the package globally until step 6.

1. Make a scratch project. In it, run `pi install -l npm:<name>@<version>`.
2. Run the gate's scan on the package source. Write a manifest that lists only the new
   package, in the format of `policy/pi-packages.json`. Then run this command from the
   kit root:
   `bash -c '. lib/admission.sh; admission_scan <manifest> <dir> policy/pi-admission-exceptions.tsv'`.
   `<dir>` is the folder that holds `npm/node_modules/<name>`. For a project install,
   find it under the scratch project's `.pi` folder. If the scan prints a VIOLATION,
   stop, or write the reason for an exception row first.
3. Do one headless run with stdin closed, for example
   `PI_CLAUDE_SDK_DEBUG=/tmp/trial.log pi -p "say hi" < /dev/null`. Print mode (`-p`)
   waits on an open stdin.
4. Do a session of three turns or more with `PI_CLAUDE_SDK_DEBUG=<logfile>` set. In the
   log, make sure that the route is `live` from turn 2 on. Make sure that the share of
   cache-read tokens stays within 2 points of a baseline run without the package.
5. Test the package in a child (a session that pi-actors starts). A project install
   reaches children only after you trust the folder.
6. Before the global install:
   - Pin the exact version in `policy/pi-packages.json`.
   - Back up `~/.pi/agent/settings.json`.
   - Write the rollback line, for example
     `cp ~/.pi/agent/settings.json.bak ~/.pi/agent/settings.json`.
7. Run `install.sh`, then run `bash test/unit/admission.test.sh`. Add a row to
   `policy/pi-admission-exceptions.tsv` only for a hit that you understand.
