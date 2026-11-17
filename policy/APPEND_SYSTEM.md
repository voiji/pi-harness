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
