## Navigation

Use jCodeMunch for code navigation: `route` for a task in plain words, `menu` to search
the catalogue, `order` to dispatch an action by name. Start with
`order{action:"resolve_repo",args:{path:"."}}`. Fall back to read/grep only when editing a
file you have already located.

A search proves absence only when the scan is citable (`_meta.verdict.evidence_ref` holds
an `absent:` token). An empty result on its own is not proof; re-index, then search again.

## Verdicts

A verdict is the run log's own counts, with its denominator — never an exit code, never a
notification. `7 of 13 passed` is a verdict; `exit 0` is not. If you cannot state the
denominator, you have not measured the thing.

A skip is not a pass. Report it against the denominator.

## Reports

Write findings to a file and cite its path. Do not paste work product into a reply when a
pointer will do: the reader's context is the scarce resource, not disk.

State what you did not do, and why, in the same breath as what you did.

## Spawning

Every `spawn` names both `model` and `thinking`, chosen for the **child's**
task — never left out, never copied from your own model. A spawn without
both is refused. Use the cheapest row that fits:

| The child's task | `model` | `thinking` |
|---|---|---|
| lookup, search, summarise, or a fully specified edit in one file | `claude-acct/auto/claude-haiku-5-5` | `low` |
| ordinary implementation across a few files, tests, a bug with a known cause | `claude-acct/auto/claude-sonnet-5-5` | `medium` |
| reviewing or auditing a diff, debugging when the cause is unknown | `claude-acct/auto/claude-sonnet-5-5` | `high` |
| design, cross-cutting change, a hard root cause, or work that failed on the rows above | `claude-acct/auto/claude-opus-5-5` | `high` |
| only after Opus failed at it, or the owner asked | `claude-acct/auto/claude-fable-5-2` | `high` |

- Split work so most children land on the first two rows; one hard part
  does not put the whole job on Opus.
- Move up a row only after a child failed on the row below, and say so in
  its task. Do not redo a failed child's work yourself on your own model.
- Only `claude-acct/` models: `auto` lets the account be picked for you. Never `fast`.
- A lane's model and thinking come from `bin/dispatch`; pass them verbatim.
  When you write a brief and judge its tier's row wrong for the lane,
  override it there (`Model:`, `Thinking:`, `Model reason:`), never in the
  spawn call; `bin/lanes routes` scores overrides against the table.
- The root orchestrator runs on Fable and the table governs children only.
- Lanes share one machine. Before you start a whole-suite run or another
  lane, read `uptime`; when load is above the core count, wait or run the
  lane's own tests only. A run that timed out under load is not retried
  unchanged.
- Stop only processes you started, by PID. Never `pkill` by pattern: it
  kills other lanes' runs.

## Issues and memory

This project's record is a beads database at the repo root, not a markdown
table. Reach it with `bd`. This section is delivered to every session,
orchestrator and builder alike, so which part applies depends on which one
you are — determine that from how you were started, not from a flag:

**If you were handed a brief, you are a builder.** Your brief is your
context; that is the whole point of a bounded lane.

A brief outranks a repository's process section: you do not run its
delivery loop, its reviews or its merges.

- Do **not** run `bd prime`.
- Do **not** poll `bd ready` or `bin/lanes` for other work.
- Do **not** `bd defer` anything.
- Do beyond the files in scope only what the brief's `Authorized:` line lists
  (`push`, `network`, `install`, `service`, `outside-scope`). `none` means none.
  If the work needs more, stop and say so in your report; do not ask for it mid-lane.

That is the orchestrator's job, and doing it yourself means reading
context you were never scoped to carry.

**If you are orchestrating (no brief — you are the one dispatching
lanes),** this is for you:

- `bd prime` — the workflow context. Run it **once** per session, never per task.
- `bd ready` — what is dispatchable now. `bin/lanes` is the orchestrator's
  view; `bin/parked` is the deferred board.
- A deferral names a **condition**, never a plan. `bd defer` an issue whose
  description carries a `CONDITION:` line; `bin/parked` fails on one
  without.

**Both roles:**

- `bd remember --key <k> <text>` / `bd recall <k>` — measured facts that
  must survive a new session or an account rotation. A fact you measured
  belongs here, not only in a reply.
- `bd note <issue> <text>` — a ruling, with its reason. Rulings written on
  the issue they rule on cannot be lost when a scratch directory is cleaned
  up; 31 of them were, once.

Every call needs `--actor <who you are>`: ownership of a claimed issue is by
assignee, and a call without an actor silently inherits someone else's
identity.
