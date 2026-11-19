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

## Issues and memory

This project's record is a beads database at the repo root, not a markdown
table. Reach it with `bd`:

- `bd prime` — the workflow context. Run it **once** at the start of a
  session, never per task.
- `bd ready` — what is dispatchable now. `bin/lanes` is the orchestrator's
  view; `bin/parked` is the deferred board.
- `bd remember --key <k> <text>` / `bd recall <k>` — measured facts that must
  survive a new session or an account rotation. A fact you measured belongs
  here, not only in a reply.
- `bd note <issue> <text>` — a ruling, with its reason. Rulings written on
  the issue they rule on cannot be lost when a scratch directory is cleaned
  up; 31 of them were, once.

Every call needs `--actor <who you are>`: ownership of a claimed issue is by
assignee, and a call without an actor silently inherits someone else's
identity.

A deferral names a **condition**, never a plan. `bd defer` an issue whose
description carries a `CONDITION:` line; `bin/parked` fails on one without.
