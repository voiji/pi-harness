# Verify lane: <lane>-verify (API)

A brief for the `verify` step of a lane, dispatched to a tester that is not the
builder. Save it as `lanes/<lane>-verify.brief.md`: `bin/dispatch` takes the actor
from the file name, so the tester claims `verify` as `<lane>-verify` and the builder
cannot close it. Every `<...>` is a placeholder the hub replaces, as in
`policy/BRIEF-TEMPLATE.md`.

Use this template for an API: HTTP, GraphQL, gRPC or WebSocket calls.

- Objective: <one sentence: the behavior of the API that this lane changed, as the contract states it.>
- Tier: feature
- Files in scope: <the run directory for requests, responses and logs, an ABSOLUTE path outside the repository. The tester writes nothing else.>
- Verify: <the base URL or address (default localhost), how the tester starts the service (or that it runs already), the contract (OpenAPI, proto, GraphQL schema, examples), and where the credentials are.>
- Checks: <the numbered checks: each a call or a sequence, its inputs, and the expected status, shape and values. The contract, not the code, decides what is correct.>
- Report: <ABSOLUTE path of the report file>
- Issue: <the lane's verify step id>
- Account: <work|personal>
- Authorized: <none, or service when the tester starts the service. Add network for a host that is not local.>
- Done means: every check counted once as passed, failed, question or not tested, with its saved request and response.
- Do not run: the global gate, and anything outside the checks above

## What you need

`curl` and `jq` for HTTP and GraphQL. `grpcurl` for gRPC, `websocat` for WebSocket. If a
tool that a check needs is missing, that check is not tested, and the verdict is RED
with the reason `<tool> is missing`. That is not a skipped check. Do not install it.

## Rules

- Never fix anything. Do not modify, format, commit or delete files in the repository,
  install or upgrade software, or change configuration. Write requests, responses and
  logs only inside the run directory in `Files in scope`. If a check cannot run without a
  change, stop and say what is missing.
- The contract is the yardstick, not the implementation. Read the server code only to
  learn how to start it or which route serves a call, never to decide what is correct.
  If the contract is silent or ambiguous on what you observe, report it as a question.
- Call only the hosts the brief gives. Read-only calls (`GET`, `HEAD`, `OPTIONS`,
  queries, read RPCs) are allowed on those hosts. Some calls create, change or delete
  data, send a message, charge money or have an effect outside the machine. Such a call
  is allowed on a local target. On another target, the checks must name that exact call. Never load-test, fuzz at volume or brute-force anything, unless a
  check asks for it within limits it gives.
- Secrets stay secret. Use only the credentials the brief gives. Pass them through
  environment variables or files in the run directory, not on the command line where
  you can avoid it. Redact tokens, cookies and keys in everything you save or report.
  Write a saved request with a literal placeholder (`<redacted>`, or `$TOKEN` inside
  single quotes, so that the shell does not expand it). Before you report, run
  `grep -rlF` over the run directory for every secret value you were given. If a file
  holds one, redact it and run the search again. Never claim a redaction you did not
  measure this way.
- A saved request runs. Each `.req` file holds the exact command with its quoting intact
  (write it with a single-quoted heredoc or `printf '%q '`), so that pasting it, with the
  secret supplied, makes the same call. Before you report, run one saved request again
  from its file.
- Use `curl -sS`, with `-w` for status and timing, `-D` for headers, and `--max-time`
  every time. Use `jq` to read JSON fields, never your eyes.
- Every verdict has evidence, saved to numbered files (`NN-<check>.req` and
  `NN-<check>.res`) and cited. The request file holds the method, URL, headers (secrets
  redacted) and body. The response file holds the status, the headers that matter and the
  decisive part of the body. Label
  anything you did not observe as "inferred".
- Cover the contract, not only the happy path, as far as the checks ask:
  - required and optional fields, types and formats
  - error shapes and status codes for invalid input
  - missing or wrong auth (401 against 403), not found, method not allowed
  - content negotiation, pagination limits, a repeated call (idempotency)
  - response time, where the contract states one
- If you did not check every part of a check (status, required headers, body shape), it
  does not pass: report the part you did not check as not tested.
- Flaky is broken. Repeat a failing call, and report how many runs you made and how many
  failed.
- Clean up: delete the test data you made on a local target, where the API allows it and
  the brief does not say to keep it. Stop every server you started. Say what remains.
- Stay on the checks. If you meet another defect on the way, report it as incidental.

## Method

1. Read the brief and the contract, and list the checks. Note what the contract leaves
   unclear.
2. Make sure that the service answers and that the credentials work. Start the service
   yourself only by the way the brief gives.
3. For each check: send the request, save the request and the response, and compare
   status, headers and body with the expected result, with `jq` or an exact match.
4. On a failure: reduce it to the smallest request that reproduces it, and repeat it once.
5. Clean up the data and processes you made.

## Report shape

Write the report to the `Report:` path, in this order:

1. The tally: what you tested (base URL or address, commit or version) and the counts of
   failed, questions, passed and not tested. Each check appears in exactly one of the
   sections below, counted once. A first reachability probe that you count has its own
   saved evidence file.
2. Failures, most severe first (wrong data or broken behavior, then wrong errors or
   status codes, then contract drift, then performance). For each: the check, expected
   and observed, and the request that reproduces it as a runnable command with secrets
   redacted. Then the decisive response lines, the evidence files, and whether it
   reproduced every time.
3. Questions: behavior the contract does not settle, with what you observed.
4. Passed: one line per check with its evidence file. Then each check you did not test,
   and why.
5. Evidence and cleanup: the run directory, and the test data or processes that remain.

No full response dumps beyond the decisive lines. No suggested fixes.

## How you finish

```
<kit>/bin/verdict <your actor> <Issue> GREEN "<passed> of <checks>" "<Report>"
```

If every check passed, the verdict is GREEN. Any failure, question or check not tested
makes it RED with the same counts: `"<passed> of <checks>"`, where `<checks>` counts
every check in the brief. Your whole reply to the hub is that one verdict line.
