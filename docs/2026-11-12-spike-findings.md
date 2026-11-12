# Pi harness spikes — 2026-11-12

Throwaway probes. Output is an answer, not code to keep.

## Setup (kept — wanted either way)
- `pi` 1.5.2 at `~/.local/bin/pi`; `claude` 2.1.270 at `~/.local/bin/claude`
- Installed: `npm:pi-claude-subscription` (0.2.4), `npm:pi-actors` (0.2.9)
- `~/.pi/agent/settings.json` → `packages: [pi-claude-subscription, pi-actors]`
- `~/.pi/agent/claude-sdk.json` → `{ maxSessions: 3, idleMinutes: 20 }` (shim path removed after spikes)
- 14 claude-sdk models resolve, incl. `claude-fable-5-1`, `claude-opus-5`,
  `claude-sonnet-5-5`, `claude-haiku-5-5`, `claude-haiku-4-5`

## Spike 1 — does claude-sdk run on the subscription? PASS
`pi -p --model claude-sdk/claude-haiku-4-5 "...SPIKE1..."` → `SPIKE1`, exit 0, **4.3 s wall**.

Instrumented shim recorded the spawned claude process:
```
pwd=<spike>  CLAUDE_CONFIG_DIR=~/.claude-personal
API_KEY=<unset>  APP=pi-claude-subscription/0.2.4
```
→ subscription path, API key scrubbed, honest client app.

## Spike 2 — can a pi-actors child run a claude-sdk model? PASS
Orchestrator `claude-sdk/claude-sonnet-5-5` spawned `builder-a`
(`claude-sdk/claude-haiku-4-5`, `cwd=lane-a`).

Child session recorded `model_change: {provider: "claude-sdk", modelId: "claude-haiku-4-5"}`
— the provider **does** resolve in children (extension discovery is not disabled in
`broker/server.ts:childArgs`).

Events log timings: `spawn` 13:43:49.859 → `procStart` .956 → `hello` 13:43:50.757
→ `ack` 13:43:52.545 → `send{to:root, tag:report, body:"DONE"}` 13:43:53.467.
**3.6 s spawn→report** for a one-write task. Child wrote `lane-a/child-proof.txt`
= `HELLO-FROM-CHILD`. Empty stderr.

### Trap hit, worth keeping
First `cat` of the proof file reported "No such file or directory" and looked like a
failure. It was a **race**: `pi -p` returns at end of the root's turn (root `disconnect`
13:43:50.498) while the child works on for another 3 s. Verdict read from the parent's
exit is a lie about the tree. Poll for the artifact, or read `status.json`.

## Spike 2b — does per-lane account routing override inheritance? PASS (discriminating)
`lane-a/.lane-env → LANE_ACCOUNT=personal`, `lane-b/.lane-env → LANE_ACCOUNT=work`.
`pathToClaudeCodeExecutable` → shim that reads `$PWD/.lane-env` and exports
`CLAUDE_CONFIG_DIR=$HOME/.claude-$LANE_ACCOUNT` before `exec`ing the real binary.

Orchestrator launched on **personal**; child spawned into **lane-b**:
```
pwd=<spike>        CLAUDE_CONFIG_DIR=~/.claude-personal   <- orchestrator
pwd=<spike>/lane-b CLAUDE_CONFIG_DIR=~/.claude-work       <- child
```
Child succeeded (`lane-b/child-proof.txt` = `HELLO-FROM-B`), so **both accounts hold a
live login**. Spike 2a was non-discriminating (lane-a's account == inherited); 2b is the
one that proves it.

## Source facts read, not guessed
- `pi-actors/src/runtime.ts:227 childEnv()` — strips only `HERDR_*` / `PI_ACTORS_*`, so
  headless children inherit `CLAUDE_CONFIG_DIR`.
- `pi-actors/src/broker/server.ts:171` — tmux-pane children get only
  `PI_ACTORS_HOME`, `PI_ACTORS_SOCKET_DIR`, `PATH`. **`pane:true` under tmux silently
  falls back to `~/.claude`.** The cwd-derived shim is immune to this, because it reads
  the lane, not the environment.
- `spawn` has no `env` argument (`src/index.ts:676-683`): `task, name, model, thinking,
  fast, fork, cwd, pane, timeout_minutes, resume`.
- `pi-claude-subscription/src/session.ts:63` — scrubs `ANTHROPIC_API_KEY`,
  `ANTHROPIC_AUTH_TOKEN`, Bedrock/Vertex/Foundry. **Does not scrub
  `ANTHROPIC_BASE_URL`** → `headroom wrap` would redirect subscription traffic.
- pi skills use the same `SKILL.md` + frontmatter format as Claude Code → existing
  skills are symlinkable.
- `pi-actors` `fast: true` is rejected for claude-sdk. Fast mode is API-only.

## Consequences for the design
1. Builder tier on the subscription is **viable** — the cost argument holds.
2. Account selection is a property of the **lane**, not the process tree. One shim,
   one `.lane-env` line, works for orchestrator and every builder, headless or paned.
3. `maxSpawns` must be derived: 1 builder = 1 pi process = ≥1 `claude` process.
4. Never read a tree's verdict from the orchestrator's exit.

## Spike 3 — is headroom in pi's inference path? ANSWER: not in your terminal; YES if pi is launched from inside Claude Code

I first claimed "parked, not in the path" from reading `session.ts:143 settingSources: []`.
That reasoning was incomplete and the measurement that follows contradicted it.

**Measured.** `~/.headroom/logs/proxy.log`, my exact spike window (2026-11-12 14:42–14:46):
```
PERF model=claude-haiku-4-5   msgs=1  tok_before=198  tok_saved=0  client=claude-code
PERF model=claude-haiku-4-5   msgs=3  tok_before=706  tok_saved=0  client=claude-code
PERF model=claude-sonnet-5-5  msgs=2  tok_before=302  tok_saved=0  client=claude-code
PERF model=claude-sonnet-5-5  msgs=5  tok_before=567  tok_saved=0  client=claude-code
   (5 haiku-4-5 + 4 sonnet-5-5 rows; 253 log lines in window)
```
Those are pi's spike calls — tiny contexts (msgs=1–5, 198–713 tokens). Distinguishable from
this Claude Code session's own traffic in the same window (`model=claude-opus-5`,
msgs=101–134, tok_before 83k–96k).

**Provenance, chased to the end:**
- `https_proxy=http://127.0.0.1:9801` is **not** in `.zshrc`/`.zshenv`/`.zprofile`/`.secrets`.
- `env -i HOME=… zsh -l` → **NONE**. A real terminal has no proxy var.
- It comes from Claude Code's `settings.json` `env` block, which Claude Code injects into
  its own subprocesses — including the Bash tool I ran pi from.

So: pi inherited `https_proxy` **from me**, and passed it to its claude child.
(An earlier `zsh -l -c` check appeared to confirm the proxy was ambient; it was void —
`zsh -l -c` inherits the caller's environment. Only `env -i` settles it.)

**Conclusions**
1. In your terminal, `settingSources: []` + no proxy env ⇒ pi goes direct to
   api.anthropic.com. **Headroom is genuinely not in the path.** Park stands.
2. But launching pi from inside a Claude Code session (or any `headroom wrap`ped shell)
   **silently** routes pi's subscription traffic through headroom. No error, no log on
   pi's side. `tok_saved=0` on every pi row because the payloads are under
   `HEADROOM_MIN_TOKENS=2000` — so today it is a pass-through, which is exactly why it
   would go unnoticed until a payload crossed 2000 tokens.
3. **Design consequence:** the shim must scrub `http_proxy`, `https_proxy` and
   `NODE_EXTRA_CA_CERTS`, so pi's inference path is identical regardless of who launched
   it. One fact, one place.

**Condition to revisit headroom for pi:** a measured pi session where tool results over
2 KB are >25% of input tokens. Until then it is excluded, not merely unconfigured.
