# `pi -p --mode json`: the measured output contract

**Date:** 2026-11-20. Measured against `pi` 1.5.2 with one live call
(`claude-sdk/claude-haiku-4-5`, `--no-tools`, prompt `Reply with exactly: OK`).
Everything below was read off that call's output, not from documentation.

## It is JSONL, not one document

`--mode json` emits **newline-delimited** JSON events on stdout — one object
per line, 18 of them for the trivial call above. Parsing it as a single
document fails (`Extra data: line 2 column 1`). Read it line by line.

Event `type` values seen, in order:

```
session        version, id, timestamp, cwd
agent_start
turn_start
message_start  message.role = system | user | assistant
message_end
message_update one per streaming delta (thinking_start/delta/end, text_start/delta/end)
turn_end       message + toolResults[]
agent_end      messages[] (the whole transcript), willRetry
agent_settled  aborted: true|false
```

## Errors are NOT JSON

`--mode json` governs the success stream only. A failure prints plain text on
stderr and exits nonzero — measured with an unresolvable model:

```
$ pi -p --mode json --model zzz/no-such-model-xyz "hi"; echo $?
Error: Model "zzz/no-such-model-xyz" not found. Use --list-models to see available models.
1
```

So the contract for a caller is: **check the exit code, parse stdout as JSONL,
read stderr as prose.** Do not try to parse an error as JSON.

## The fields that make this measurable

Every assistant `message_start`/`message_update`/`message_end`/`turn_end`
carries a `usage` block, and the terminal ones carry timing:

```json
"usage": {
  "input": 1705, "output": 44,
  "cacheRead": 0, "cacheWrite": 0,
  "totalTokens": 1749,
  "cost": { "input": 0.001705, "output": 0.00022,
            "cacheRead": 0, "cacheWrite": 0,
            "total": 0.001925,
            "totalFromProvider": false }
},
"durationMs": 1537,
"thinkingLevel": "medium",
"responseModel": "claude-haiku-4-5-20251001",
"stopReason": "stop",
"api": "claude-agent-sdk", "provider": "claude-sdk"
```

Three things to know before trusting `cost`:

1. **`totalFromProvider: false`** — the figure is pi's own estimate from a
   price table, not a number the provider reported. It is a *comparable unit*
   across runs, not a billing record.
2. **On a subscription it is not money at all.** `provider: claude-sdk` routes
   through the Claude Code login, so the real expenditure is subscription
   quota. The dollar figure is a list-price shadow price.
3. **`cacheRead`/`cacheWrite` are separate** from `input`, which matters:
   repeated trials warm the prompt cache and a warm run can cost a fraction of
   a cold one. Any comparison must say which it measured.

## The kit's own context cost

That call had **zero tools** and still sent **1705 input tokens**. The system
message is pi's preamble plus this kit's `policy/APPEND_SYSTEM.md` addendum
(Navigation, Verdicts, Reports, Issues and memory), plus `cwd` and an
`mcp_servers` section listing codemode servers whose tools are not declared.

So the kit's policy is paid on every call. If you ever benchmark pi against
another harness, decide explicitly whether that addendum counts as pi's cost
or as the kit's — it is roughly the floor of any pi run here.

## Other measured CLI facts worth not rediscovering

- `--print, -p` is the non-interactive mode; exit 0 on success, 1 on a
  resolution failure.
- `--session-id <id>` is idempotent: it uses the current directory's existing
  session with that id, **creating it otherwise**. That is the primitive for
  resumable external drivers; `--no-session` is the fire-and-forget one.
- `--tools` / `--exclude-tools` take comma-separated names or `*` patterns;
  an entry beginning `mcp__` is required to drop MCP tools.
- `--no-context-files` suppresses `AGENTS.md`/`CLAUDE.md` discovery, so a
  caller can guarantee a clean context instead of inheriting the tree's.
- `--mode rpc` exists and is **unmeasured** — `--help` names it and nothing
  more. Do not assume its shape.
- `pi auth print-api-key` / `print-bearer-token` are documented as being
  "for an external client", so pi is designed to broker credentials to other
  tools.
- A `thinking` block appeared with `thinkingLevel: "medium"` without any
  `--thinking` flag, so thinking is on by default and bills output tokens.
