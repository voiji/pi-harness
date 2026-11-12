# Pi harness — baseline design (sub-project 1 of 3)

Date: 2026-11-12. Approach A approved by owner.
Measured facts behind every claim here: [`../2026-11-12-spike-findings.md`](../2026-11-12-spike-findings.md).

## Why

[HarnessTax](https://harnesstax.github.io/) (Pan et al., 2026) measures 21 model–harness
pairs and finds the harness barely moves success rate (±2% on SWE-bench Lite) but moves
cost up to 5×. Claude Fable 5: 97.8% in Claude Code vs 96.7% in Pi, at **$1.33 vs $0.67**.
Pi reaches the Pareto frontier with four tools (read/write/edit/bash); Claude Code's mean
initial context is **>10× Pi's**. The tax starts at the first model call.

A lean harness is therefore the precondition for an affordable hub-and-spoke: the
orchestrator can only stay cheap if the harness under it is cheap per turn.

## Scope

**In:** account resolution and switching, the `claude` shim, environment hygiene,
jCodeMunch MCP, graphify skill, a small global context file, and a headroom decision
record.

**Out — sub-project 2 (orchestrator kit):** `lane.sh` port from pdfleap, brief/report
protocol, `pi-actors` dispatch policy, `pi-verified-goal` wiring, model-tier policy,
`maxSpawns` derivation, usage-limit detection. **Out — sub-project 3:** *wiring* headroom
into pi (the decision record below is in scope; acting on it is not).

Sub-project 1 must stand alone: after it, `pi` is usable by hand on either account, with
jCodeMunch and graphify, and nothing silently depends on who launched it.

## Facts this design rests on (all measured, not assumed)

1. `claude-sdk` runs on the subscription from pi: 4.3 s, exit 0, `ANTHROPIC_API_KEY`
   scrubbed, `APP=pi-claude-subscription/0.2.4`.
2. A `pi-actors` child **can** run a `claude-sdk/*` model — child session recorded
   `model_change {provider: "claude-sdk", modelId: "claude-haiku-4-5"}`. Builders on the
   subscription are viable; the cost argument holds.
3. Per-lane account routing works: orchestrator on `personal`, child spawned into a lane
   pinned `work`, shim observed `CLAUDE_CONFIG_DIR=…/.claude-work` for the child.
   Both accounts hold live logins.
4. Two silent environment dependences exist, and both are this design's main target:
   - `pi-actors/src/broker/server.ts:171` — tmux-pane children inherit only
     `PI_ACTORS_HOME`, `PI_ACTORS_SOCKET_DIR`, `PATH`. `pane:true` under tmux would
     **silently bill `~/.claude`**.
   - Launching pi from inside a Claude Code session inherits
     `https_proxy=127.0.0.1:9801` from Claude Code's `settings.json` `env` block, routing
     subscription traffic through headroom with no error. Measured: pi's own calls in
     headroom's log. `tok_saved=0` only because payloads are under
     `HEADROOM_MIN_TOKENS=2000` — a pass-through that would start mutating silently once
     a payload crossed 2 KB.

## Architecture

Four components. The guiding property: **pi's inference path must be identical regardless
of who launched it**, because both known bugs are violations of exactly that.

```
         ~/.pi/agent/claude-sdk.json
         pathToClaudeCodeExecutable ──┐
                                      v
pi ──► pi-claude-subscription ──► bin/claude-for-pi ──► real claude ──► api.anthropic.com
                                      │                                  (direct)
                                      ├─ resolve account  ──► CLAUDE_CONFIG_DIR
                                      └─ scrub env        ──► no proxy, no base-url
```

### 1. `bin/claude-for-pi` — the shim

Resolves the account, scrubs the environment, `exec`s the real `claude`. Because it
`exec`s, it keeps its own PID, so it is also the hook any future measurement attaches to.

**Account resolution order — one fact, one place.** First match wins:

| # | Tier | Source |
|---|---|---|
| 1 | lane/project pin | nearest `.lane-env` containing `LANE_ACCOUNT=<name>`, walking **up** from `$PWD` (see bounds below) |
| 2 | session override | `PI_ACCOUNT` env var |
| 3 | active pointer | `~/.pi/agent/account` (one line) |
| 4 | — | **fail closed** |

Walking up means a pin at a repo root covers every subdirectory a builder might `cd` into.

**Walk bounds — `$HOME` is exclusive.** The walk tests each directory from `$PWD` upward
and stops *before* reading `$HOME/.lane-env`, and never reaches `/`. A stray `.lane-env`
in the home directory would otherwise pin every lane on the machine from one unnoticed
file — the same silent-global-default failure this design exists to remove. A lane
directly in `$HOME` therefore cannot be pinned; it falls through to tier 2 or 3.

**Nearest wins, and the winner is named.** `pi-acct get` prints the *path* of the
`.lane-env` it used, not just the account. A stale pin in a parent directory is otherwise
invisible, and "nearest wins" is only debuggable if you can see which one was nearest.

Note the spike did **not** exercise the walk: in spike 2b the child's `$PWD` *was* the
lane root holding `.lane-env`. The walk, its `$HOME` bound, and multi-pin precedence are
covered hermetically by smoke checks 1–2 instead, which is why those run offline on every
change.

Inherited `CLAUDE_CONFIG_DIR` is **ignored**, with a one-line warning to stderr. It is
deliberately not a tier: it is the variable the tmux bug corrupts, and honouring it would
reintroduce the dependence this design exists to remove.

**Name → directory** is by convention, not a table: `<name>` → `~/.claude-<name>`, with
the reserved name `default` → `~/.claude`. A table would duplicate a fact the directory
names already carry, and duplicated facts drift.

**Environment scrub.** Unset before `exec`:
`http_proxy`, `https_proxy`, `no_proxy`, `NODE_EXTRA_CA_CERTS` (Claude Code's injected
proxy block), `ANTHROPIC_BASE_URL` (`headroom wrap`), `ANTHROPIC_CUSTOM_HEADERS`
(`X-Headroom-*`, meaningless once direct).

`ANTHROPIC_API_KEY` / `ANTHROPIC_AUTH_TOKEN` / the Bedrock-Vertex-Foundry switches are
**not** scrubbed here — `pi-claude-subscription/src/session.ts:63` already owns that, and
duplicating it would create a second place to maintain. The smoke test asserts the
property instead of the implementation.

### 2. `bin/pi-acct` — the switch

- `pi-acct` / `pi-acct get` — print the resolved account **and which tier decided it**.
  Tier attribution is the whole point: a wrong account must be diagnosable in one command.
- `pi-acct set <name>` — write `~/.pi/agent/account`. Refuses a name whose directory does
  not exist.
- `pi-acct status` — enumerate accounts by globbing `~/.claude*`, mark the active one.

Takes effect on the **next** `claude` child, because the shim resolves per spawn. In-flight
children keep the account they started on — so switching is safe while lanes run.

### 3. Wiring

- `pi mcp add jcodemunch -- uvx jcodemunch-mcp` (the registration Claude Code uses).
- Symlink `~/.claude/skills/graphify` → `~/.pi/agent/skills/graphify`. pi uses the same
  `SKILL.md` + frontmatter format, verified by inspection.
- `policy/APPEND_SYSTEM.md`, kept **under 40 lines**: jCodeMunch-first navigation, verdict
  discipline (counts with denominator, never an exit code), reports go to files not stdout.
  Not a port of `CLAUDE.md` — see Risks.

### 4. Headroom decision record

Excluded, deliberately, not merely unconfigured — the shim scrubs the proxy vars.

**Condition to revisit:** a measured pi session in which tool results over 2 KB account for
more than 25% of input tokens. Until that is measured, headroom buys nothing here (pi's
premise is already 10× less context) and risks a prompt-shape-sensitive billing route.

## Error handling

- **Shim, unresolvable account:** exit 78 (`EX_CONFIG`) naming the account, the tier that
  chose it, and the `pi-acct set` fix. Never `exec`s. Never falls back to `~/.claude` —
  a silent fallback is the tmux bug.
- **Shim, ignored `CLAUDE_CONFIG_DIR`:** proceed, warn once on stderr.
- **`pi-acct set` with a bad name:** refuse, exit non-zero, list valid names.
- **Honest limit:** login state lives in Keychain under `Claude Code-credentials-<hash>`
  with an unknown hashing scheme, so the shim can check only that the *directory* exists.
  A directory that exists but is logged out fails at the first API call, not at the shim.
  Documented rather than papered over.

## Testing — `test/smoke.sh`

Prints counts with denominators; exit code is not the verdict.

| # | Check | Kind |
|---|---|---|
| 1 | each resolution tier wins in order, against temp dirs | pure, offline |
| 2 | walking up from a subdirectory finds a repo-root pin | pure, offline |
| 3 | child env **diffed against a clean-launch baseline** — no inherited variable survives | hermetic, via a fake `claude` that dumps env |
| 4 | unresolvable account ⇒ exit 78, no exec | hermetic |
| 5 | one live `pi -p` per account returns expected text | live |
| 6 | **no new headroom log rows for the window of check 5** | live, billing-route oracle |
| 7 | `pi mcp list` reports jcodemunch ready; graphify discoverable | live |

Check 6 is the oracle that catches regression of the inherited-proxy bug, and check 3 is
its hermetic counterpart. Checks 1–4 run with no API calls, so they are cheap enough to
gate every change.

Check 6 needs an absent-evidence rule, or it passes for the wrong reason: if the headroom
proxy is not running there are no rows to find, and "no new rows" is vacuously true. So it
must first assert the proxy **is** up (`pgrep -f 'headroom.*proxy'` and a readable
`~/.headroom/logs/proxy.log`) and report `SKIPPED — headroom not running` otherwise.
A skip counts against the denominator; it is never a pass.

A fake `claude` that dumps its environment makes check 3 hermetic — the same trick as the
spike's instrumented shim, kept as a test fixture rather than thrown away.

**Check 3 must not be a list of the six variables known today.** An enumerated scrub list
is a fact stored in two places — the shim and the test — and it only ever catches what was
already thought of. Instead: capture a baseline env by launching the shim from
`env -i HOME=… PATH=…`, then launch it again from a deliberately polluted environment
(proxy vars, `ANTHROPIC_BASE_URL`, `ANTHROPIC_CUSTOM_HEADERS`, `CLAUDE_CONFIG_DIR`,
`POWERNAP_HOME`) and **diff the two child environments**. Any variable that differs other
than the ones the shim intentionally sets is a failure. That way a new injected variable —
from a Claude Code release, a `headroom wrap` change, or a future `rclaude` edit — fails
the check without anyone updating a list.

## Risks

- **Prompt-shape sensitivity of the billing route.** The extension README records a 400
  "Third-party apps now draw from your extra usage" under pi's *default* prompt on a Max
  plan, resolved by its Claude-tuned prompt. So any change to the system prompt —
  `APPEND_SYSTEM.md` here, `pi-minimum-sufficient-output`'s `<mso_policy>` section in
  sub-project 2 — must be followed by re-running smoke checks 5 and 6. This is why the
  global context file is capped at 40 lines and is not a port of `CLAUDE.md`.
- **`APPEND_SYSTEM.md` auto-discovery is unverified.** Referenced as a pi convention by
  `pi-minimum-sufficient-output`'s README but not confirmed here. If pi does not discover
  it, the fallback is `--append-system-prompt <file>` in a thin launcher. Resolve during
  implementation; do not assume.
- **`pi install ./local/path` keeps a copy, not a live link** (unverified). If installing
  the kit snapshots it, iterating means reinstalling. Check early; if true, the shim is
  referenced by absolute path from `claude-sdk.json` anyway, so only packaged extensions
  would be affected.

## Deferred, each with a condition

Per `park-with-a-condition`: a deferral names a condition, never a plan.

| Deferred | Condition that reopens it |
|---|---|
| Headroom for pi | a measured pi session where >25% of input tokens are tool results over 2 KB |
| Usage-limit **detection** (the "detect" half of detect-park-ask) | `pi-verified-goal`'s usage-limit signal is confirmed structured, not string-matched on provider text — claude-sdk's error shape may differ |
| `maxSpawns` value | first multi-lane run measured; 1 builder = 1 pi process = ≥1 `claude` process, and pdfleap's 2026-10-09 session killed 5 of 6 agents under contention |
| Promoting the kit to a `git:` pi package | the shim and `pi-acct` go two weeks without a breaking change |

## Success criteria

**Precondition.** `~/.pi/agent/claude-sdk.json` sets `pathToClaudeCodeExecutable` to
`bin/claude-for-pi` by absolute path. It currently does **not** — it was restored to
`{maxSessions: 3, idleMinutes: 20}` after the spikes, so the shim is unwired and `pi-acct`
has nothing to point at. Wiring it is the first implementation step, and until it is done
every criterion below is untestable.

1. `pi-acct set work && pi -p "…"` runs on the work account; `set personal` on personal —
   each confirmed by the shim's resolved directory, not by the reply.
2. A lane pinned `LANE_ACCOUNT=work` uses work even when the pointer says personal, from
   any subdirectory of that lane.
3. Launching pi from inside a Claude Code session produces **no** new headroom log rows.
4. `smoke.sh` reports `7 of 7`.
5. jCodeMunch answers a query and graphify is listed, from a plain `pi` session.
