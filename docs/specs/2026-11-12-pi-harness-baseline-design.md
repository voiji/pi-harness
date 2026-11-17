# Pi harness — baseline design (sub-project 1 of 3)

Date: 2026-11-12. Approach A approved by owner.
Revision 2, after an adversarial review on Fable; every finding below was re-verified
directly before being accepted. Review log: [`../reviews/2026-11-12-baseline-spec-review.md`](../reviews/2026-11-12-baseline-spec-review.md).
Measured groundwork: [`../2026-11-12-spike-findings.md`](../2026-11-12-spike-findings.md).

## Why

[HarnessTax](https://harnesstax.github.io/) (Pan et al., 2026) measures 21 model–harness
pairs and finds the harness barely moves success rate (±2% on SWE-bench Lite) but moves
cost up to 5×. Claude Fable 5: 97.8% in Claude Code vs 96.7% in Pi, at **$1.33 vs $0.67**.
Pi reaches the Pareto frontier with four tools (read/write/edit/bash); Claude Code's mean
initial context is **>10× Pi's**. The tax starts at the first model call.

A lean harness is the precondition for an affordable hub-and-spoke: the orchestrator can
only stay cheap if the harness under it is cheap per turn.

## Scope

**In:** account resolution and switching, the `claude` shim, environment hygiene,
jCodeMunch MCP, graphify skill, a small global context file, and a headroom decision
record.

**Out — sub-project 2 (orchestrator kit):** `lane.sh` port from pdfleap, brief/report
protocol, `pi-actors` dispatch policy, `pi-verified-goal` wiring, model-tier policy,
`maxSpawns` derivation, usage-limit detection, and **who writes `LANE_ACCOUNT` into a
lane**. **Out — sub-project 3:** *wiring* headroom into pi (the decision record below is
in scope; acting on it is not).

Sub-project 1 must stand alone: after it, `pi` is usable by hand on either account, with
jCodeMunch and graphify, and nothing silently depends on who launched it.

## Facts this design rests on

Split by how each was established, because "measured" and "read from source" are not the
same warrant and the first revision of this spec conflated them.

### Measured, by running it

1. `claude-sdk` runs on the subscription from pi: 4.3 s, exit 0, `ANTHROPIC_API_KEY`
   scrubbed, `APP=pi-claude-subscription/0.2.4`.
2. A `pi-actors` child **can** run a `claude-sdk/*` model — child session recorded
   `model_change {provider: "claude-sdk", modelId: "claude-haiku-4-5"}`. Builders on the
   subscription are viable; HarnessTax's cost argument holds.
3. Per-lane account routing works and discriminates: orchestrator on `personal`, child
   spawned into a lane pinned `work`, shim observed `CLAUDE_CONFIG_DIR=…/.claude-work`.
4. **The session store is shared across accounts by symlink, and that is load-bearing.**
   `~/.claude-work/projects` and `~/.claude-personal/projects` are both symlinks to
   `~/.claude/projects`; all three `realpath` identically. The owner's `.zshrc` warns on
   every shell start if either stops being a symlink, so this is a deliberate, owned
   invariant — it is the mechanism behind "sessions are local, shared and
   account-agnostic", and §Risks explains why the design depends on it.
5. **Login state is checkable offline.** `claude auth status --json` (2.1.270) returns
   `{loggedIn, authMethod, orgName, configDirectory, projectsDirectory}` per config dir
   without an inference call. Verified: `work` → logged in, org `Miquido`; `personal` →
   logged in, personal org; **`~/.claude` (the default) → `loggedIn: false`.**
6. Launching pi from inside a Claude Code session inherits
   `https_proxy=127.0.0.1:9801` from Claude Code's `settings.json` `env` block and routes
   subscription traffic through headroom with no error — pi's own calls appear in
   headroom's log. `tok_saved=0` only because payloads sit under `HEADROOM_MIN_TOKENS=2000`
   (**2000 tokens, not 2 KB**), i.e. a pass-through that would begin mutating silently once
   a payload crossed that line.
7. pdfleap lanes are **siblings** of the repo (`$PARENT/pdfleap-<lane>`; ~20 such
   directories exist today), and `lane.sh` writes `.lane-env` in `export VAR=value` form
   with a trailing `. $dir/scripts/git-guard.sh`.

### Read from source, not executed

8. `pi-actors/src/broker/server.ts:171` — tmux-pane children inherit only
   `PI_ACTORS_HOME`, `PI_ACTORS_SOCKET_DIR`, `PATH`; `runtime.ts:227 childEnv()` passes
   everything else to headless children. So `pane:true` under tmux resolves the account
   from an **uncontrolled** environment. (The first revision claimed it "would bill
   `~/.claude`"; that is a guess — a tmux server started from a work shell would carry
   `CLAUDE_CONFIG_DIR`. "Uncontrolled" is the defensible claim.)
9. `pi-claude-subscription/src/cc-sessions.ts:9` — the transcript store is resolved from
   the **pi process's** `CLAUDE_CONFIG_DIR`, not the child's. See §Risks.
10. `provider.ts` `drop()` on step error, `sweep()` after `idleMinutes`, `evict()` past
    `maxSessions` — the extension respawns `claude` routinely, not once per conversation.
11. The real `claude` binary references `HTTPS_PROXY` (63×), `HTTP_PROXY` (48×), `NO_PROXY`
    (46×), `ALL_PROXY` (17×), `NODE_OPTIONS` (15×), `SSL_CERT_FILE` (16×) and
    **`CLAUDE_CODE_OAUTH_TOKEN` (59×)**. An inherited OAuth token overrides the config-dir
    login, so it can bill an account no tier ever selected.

## Architecture

Four components. Guiding property: **pi's inference path must be identical regardless of
who launched it** — both known bugs are violations of exactly that.

```
         ~/.pi/agent/claude-sdk.json
         pathToClaudeCodeExecutable ──┐
                                      v
pi ──► pi-claude-subscription ──► bin/claude-for-pi ──► real claude ──► api.anthropic.com
                                      │                                  (direct)
                                      ├─ resolve account ──► CLAUDE_CONFIG_DIR
                                      └─ env ALLOWLIST   ──► nothing inherited survives
```

### 1. `bin/claude-for-pi` — the shim

Resolves the account, rebuilds the environment from an allowlist, `exec`s the real
`claude`. Because it `exec`s it keeps its own PID, so it is also the attach point for any
future measurement.

**Account resolution — two tiers, first match wins:**

| # | Tier | Source |
|---|---|---|
| 1 | lane pin | nearest `.lane-env` declaring `LANE_ACCOUNT`, walking **up** from `$PWD` (bounds below) |
| 2 | active pointer | `~/.pi/agent/account` (one line) |
| — | — | **fail closed**, exit 78 |

**`PI_ACCOUNT` as an env tier is rejected.** It was in revision 1 and the review killed it
correctly: it is an environment variable, so it does not reach tmux-pane children
(fact 8). A pane builder and a headless builder of the same orchestrator would resolve to
different accounts from one `PI_ACCOUNT=work` — reintroducing, one tier down, the exact
bug this design exists to remove. The two RESOLUTION tiers are both read from disk, no env
tier at all — the agent directory used to reach them is a separate fact, and it honours
pi's own `PI_CODING_AGENT_DIR` override (see `lib/accounts.sh`'s `pi_agent_dir`); this
kit's own test fixtures use a differently-named variable, `PI_HARNESS_TEST_AGENT_DIR`, so
an operator's or parent process's env can never collide with it or be mistaken for a
production override.

**Walk bounds — `$HOME` exclusive.** The walk tests each directory from `$PWD` upward,
stops *before* `$HOME/.lane-env`, never reaches `/`. A stray `.lane-env` in the home
directory would otherwise pin every lane on the machine from one unnoticed file. A lane
placed directly in `$HOME` therefore cannot be pinned; it falls through to tier 2.

The `$HOME` bound holds only when the cwd is under `$HOME`. Outside it (for example a lane
under `/tmp`), the walk also stops at the first directory that the user does not own or
that group or other users can write to, and never reads a `.lane-env` there. Otherwise
another local user could plant a pin that switches the account or blocks the lane
(ultrareview finding 5).

A nearest `.lane-env` that exists but cannot be read, and a start directory that cannot be
resolved, both refuse with exit 78. Neither one falls through to tier 2 (finding 3). The
agent directory follows pi's own canonicalization of `PI_CODING_AGENT_DIR` (`~` and `~/...`
expand to `$HOME`). A value that is still relative refuses with exit 78, because pi
resolves it against its own startup directory, which the shim cannot know (finding 9).

**The walk covers a lane, not a project.** pdfleap lanes are *siblings* of the repo
(fact 7), so walking up from inside a lane never reaches the main checkout — and
`.lane-env` is added to `info/exclude`, so it is not propagated by git either. "Pin this
lane" and "prefer this account for this project" are therefore two different facts; only
the first is in scope. Project-level preference, if wanted, is a separate mechanism in
sub-project 2.

**`.lane-env` grammar — parsed, never sourced.** pdfleap's file ends with
`. $dir/scripts/git-guard.sh` (fact 7); sourcing it would execute a git guard inside the
shim. So:

- match `^[[:space:]]*(export[[:space:]]+)?LANE_ACCOUNT=["']?([A-Za-z0-9][A-Za-z0-9_-]*)["']?[[:space:]]*$`
- the `export ` prefix is **required** to be optional — pdfleap writes it, the spike's file did not
- the name charset is validated, so `LANE_ACCOUNT=../../etc` is refused, not resolved
- a file that matches zero times falls through; a file that matches more than once is an error, not a coin flip

**Name → directory** is by convention, not a table: `<name>` → `~/.claude-<name>`. A table
would duplicate a fact the directory names already carry.

**`default` is not a blessed name.** Revision 1 reserved `default` → `~/.claude`. Fact 5
shows `~/.claude` is `loggedIn: false`, so that name would pass a directory-exists check
and fail at the first API call — the silent-fallback failure mode, with a friendly name on
it. `default` is rejected like any other logged-out account.

**Environment: allowlist, not scrub list.** Revision 1 enumerated six variables to unset.
That is a denylist, it stores one fact in two places (shim and test), and fact 11 shows it
missed the uppercase proxy forms, `ALL_PROXY`, `NODE_OPTIONS`, `SSL_CERT_FILE` and
`CLAUDE_CODE_OAUTH_TOKEN` — the last of which can bill an unselected account. So the shim
**builds** the child environment instead of editing it: start empty, pass through only
`HOME`, `PATH`, `TERM`, `TMPDIR`, `LANG`/`LC_*`, `USER`, `SHELL`, plus the
`CLAUDE_*`/`DISABLE_*`/`MAX_MCP_*`/`MCP_*`/`ANTHROPIC_*` variables the extension itself
sets, plus the `CLAUDE_CONFIG_DIR` it resolved. Anything else is dropped by construction,
including variables that do not exist yet.

`ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN` and the Bedrock/Vertex/Foundry switches **are**
named here, as a carve-out applied before the prefix match. Revision 2 said they need not
be, because "`session.ts:63` owns them, and an allowlist drops them anyway" — **that was
false and was caught in implementation**: `ANTHROPIC_API_KEY` matches the `ANTHROPIC_*`
allow prefix, as `CLAUDE_CODE_OAUTH_TOKEN` matches `CLAUDE_*`. Measured against the built
shim: the key passed straight through.

So the environment rule is an allowlist by prefix **minus a bounded, named set of
credential and billing-routing overrides**. That is not a denylist in disguise: the
allowlist still rejects everything unknown, including variables that do not exist yet. The
carve-out exists only because a handful of billing switches share a prefix with variables
the extension legitimately sets (`CLAUDE_AGENT_SDK_CLIENT_APP`, `DISABLE_AUTO_COMPACT`,
`MAX_MCP_OUTPUT_TOKENS`, `MCP_TOOL_TIMEOUT`, …), which must still pass.

Ultrareview finding 7 showed that a set of eight exact names let other members of the same
families through (`CLAUDE_CODE_OAUTH_REFRESH_TOKEN`, `ANTHROPIC_FOUNDRY_API_KEY`, …). The
carve-out is now a set of anchored suffix families, audited against the names the installed
binary reads: `*API_KEY`, `*_OAUTH_*`, `*_TOKEN`, `*_TOKEN_FILE`, `*_FILE_DESCRIPTOR`,
`*_CLIENT_KEY*`, `*BASE_URL`, `*_PROXY_URL`, `*CUSTOM_HEADERS`, the provider switches
`CLAUDE_CODE_USE_<provider>`, and `CLAUDE_CODE_SKIP_*_AUTH`. The full list is in
`lib/claude.sh`. The `pi-acct` login probe builds its environment with the same function as
the shim, so the gate checks the login that the shim will use (finding 1).

### 2. `bin/pi-acct` — the switch

- `pi-acct` / `get` — print the resolved account, **which tier decided it**, and **the path
  of the `.lane-env` used** when tier 1 won. A stale pin in a parent is otherwise invisible.
- `pi-acct set <name>` — write `~/.pi/agent/account`. Refuses a name whose
  `claude auth status --json` reports `loggedIn: false` (fact 5), not merely one whose
  directory is missing.
- `pi-acct status` — per account: logged in, org, and `projectsDirectory`. One function
  enumerates accounts (directories only, login-gated); `set`, `status` and the shim all
  call it, so "which accounts exist" is computed once. Revision 1 had three derivations,
  and its `~/.claude*` glob also matched six non-directory files (`.claude.json`,
  `.claude.json.backup`, two `.recovery` files, …).

**Switch semantics — flips on the next `claude` spawn. Stated, not hedged.** Revision 1
claimed in-flight children keep their account and that switching mid-run is therefore
safe. Fact 10 makes that false: `drop()`/`sweep()`/`evict()` respawn `claude` routinely, so
a tier-2 session moves accounts at the next tool boundary after `pi-acct set`, mid
conversation. That is the right behaviour for a usage-limit switch, so it is the specified
behaviour — and `pi-acct set` prints which running pi processes will move.

The tension is recorded rather than hidden: a tier-1 pinned lane does **not** flip (that
is what a pin means), so switching accounts for pinned lanes means editing N `.lane-env`
files, which is the opposite of a cheap pointer flip. Deciding whether limit-handling
should rewrite pins belongs to sub-project 2's detect-park-ask work.

### 3. Wiring

- `pi mcp add jcodemunch -- uvx jcodemunch-mcp` (the registration Claude Code uses).
- Symlink `~/.claude/skills/graphify` → `~/.pi/agent/skills/graphify`; pi uses the same
  `SKILL.md` + frontmatter format.
- `policy/APPEND_SYSTEM.md`, **under 40 lines**: jCodeMunch-first navigation, verdict
  discipline (counts with denominator, never an exit code), reports go to files not stdout.
  Not a port of `CLAUDE.md` — see Risks.

### 4. Headroom decision record

Excluded deliberately, not merely unconfigured — the allowlist drops the proxy variables.

**Condition to revisit:** a measured pi session in which tool results over
**2000 tokens** (`HEADROOM_MIN_TOKENS`, the unit headroom actually thresholds on) account
for more than 25% of input tokens.

## Error handling

- **Shim, unresolvable account:** exit 78 (`EX_CONFIG`) naming the account, the tier that
  chose it, and the fix. Never `exec`s, never falls back.
- **Shim does *not* run the login check.** Measured: `claude auth status --json` costs
  265–411 ms (5 runs, median ~307 ms). The extension respawns `claude` routinely
  (fact 10), so that would be paid on every spawn across every lane. The shim therefore
  validates the *directory* and rejects the name `default` explicitly — `~/.claude` is the
  one known logged-out trap (fact 5). The login gate lives where it is paid once and seen
  by a human: `pi-acct set`, smoke check 6, and (sub-project 2) the lane creator that
  writes a pin.
  **Honest limit:** a tier-1 pin naming a logged-out account is not caught by the shim; it
  fails at the first API call. Closing that would need a cached login verdict, which is a
  third copy of a fact that can go stale in both directions — rejected as a worse trade.
- **Shim, `.lane-env` with multiple `LANE_ACCOUNT` lines:** exit 78. Ambiguity is an error.
- **Shim, inherited `CLAUDE_CONFIG_DIR`:** dropped by the allowlist; warn once on stderr
  that it was ignored, naming the tier that won instead.
- **`pi-acct set` with a bad or logged-out name:** refuse, exit non-zero, list valid names.
- **Torn read of the pointer file:** fails closed (exit 78). Acceptable and intended; the
  file is written atomically (temp + rename) so a torn read is already a bug elsewhere.

## Testing — `test/smoke.sh`

Reports counts with denominators. A skip counts against the denominator; it is never a
pass. The exit code is not the verdict.

| # | Check | Kind |
|---|---|---|
| 1 | each resolution tier wins in order, against temp dirs | pure |
| 2 | walk-up finds a pin from a nested subdirectory; stops before `$HOME` | pure |
| 3 | `.lane-env` grammar: pdfleap-shaped `export LANE_ACCOUNT=`, bare form, `../x` refused, duplicate lines error, git-guard line never executed | pure |
| 4 | child env is a **subset of the allowlist** after launch from a deliberately polluted environment | hermetic |
| 5 | unresolvable / logged-out account ⇒ exit 78, no exec | hermetic |
| 6 | `claude auth status --json` per account: `loggedIn`, and **`orgName` differs between the two**, matching the resolved dir | live, cheap |
| 7 | **`projectsDirectory` identical across all accounts** (the shared-store invariant, fact 4) | live, cheap |
| 8 | one live `pi -p` per account returns expected text | live |
| 9 | headroom attribution: zero rows for a **sentinel model the host session never uses**, in check 8's window | live |
| 10 | `pi mcp list` reports jcodemunch ready; graphify discoverable | live |

**Check 4 must be an allowlist assertion, not a diff.** Revision 1 proposed diffing the
child's environment against a clean-launch baseline. The review killed that: a diff only
detects pollutants you thought to inject, which is the same weakness as the denylist it
replaced. Asserting the child env is a *subset of the allowlist* catches variables nobody
has thought of, which is the only form that delivers the stated property.

**Check 9 needs a discriminator, or it tests nothing.** The inherited-proxy bug only
manifests when pi is launched from inside Claude Code — and then the host session is
writing rows to the same `proxy.log` in the same window, logged as `client=claude-code`
for both, because `CLAUDE_AGENT_SDK_CLIENT_APP` never reaches headroom. The spike
discriminated by eye on `model=` and `msgs=1–5`. So: run check 8 with a sentinel model the
host does not use, assert zero rows for *that model*, and `SKIPPED` if the host used it
too. It must also assert the headroom proxy is running (`pgrep -f 'headroom.*proxy'`,
readable log) — with the proxy down, "no new rows" is vacuously true.

Checks 1–5 need no API calls, so they gate every change.

## Risks

- **The shared `projects/` store is a dependency, not a detail.** The transcript store
  follows the **pi process's** `CLAUDE_CONFIG_DIR` (fact 9) while auth follows the
  **shim's**. The extension's "resume", "fork" and "synthesize" routes write a transcript
  via the former and expect the child to find it via the latter — so they only work across
  an account boundary *because* `projects/` is symlinked to one shared directory (fact 4).
  The spikes exercised only the "fresh" and "live" routes, so this is untested here, and
  it is the same class of gap as the walk-up. Check 7 asserts the invariant rather than
  assuming it; `anchors.jsonl` is likewise global and has no account dimension.
  **If the owner ever un-symlinks `projects/`, cross-account resume breaks** — which is
  presumably why `.zshrc` already warns about it.
- **Prompt-shape sensitivity of the billing route.** The extension's README records a real
  `400 Third-party apps now draw from your extra usage` under pi's default prompt on a Max
  plan, resolved by its Claude-tuned prompt. Any system-prompt change —
  `APPEND_SYSTEM.md` here, `pi-minimum-sufficient-output`'s `<mso_policy>` in
  sub-project 2 — must be followed by re-running checks 8 and 9. Hence the 40-line cap.
- **`APPEND_SYSTEM.md` auto-discovery is unverified.** Referenced as a pi convention by
  `pi-minimum-sufficient-output`'s README, not confirmed here. Fallback is
  `--append-system-prompt <file>` in a thin launcher. Resolve during implementation.
- **Walk-up is logical vs physical.** `cc-sessions.ts` uses `realpathSync`; the shim's walk
  is specified on `$PWD`. A symlinked lane path can therefore be two different cwds to the
  two components. The shim resolves `$PWD` with `pwd -P` before walking.
- **`pi install ./local/path` may snapshot rather than link** (unverified). The shim is
  referenced by absolute path from `claude-sdk.json` regardless, so only packaged
  extensions would be affected.

## Deferred, each with a condition

| Deferred | Condition that reopens it |
|---|---|
| Headroom for pi | a measured pi session where >25% of input tokens are tool results over 2000 tokens |
| Usage-limit **detection** | `pi-verified-goal`'s usage-limit signal is confirmed structured, not string-matched on provider text — claude-sdk's error shape may differ |
| Whether limit-handling rewrites tier-1 pins | the first multi-lane run in which a pinned lane hits a limit |
| `maxSpawns` value | first multi-lane run measured; 1 builder = 1 pi process = ≥1 `claude` process, and pdfleap's 2026-10-09 session killed 5 of 6 agents under contention |
| Project-level (not lane-level) account preference | a second project wants a standing account different from the pointer |
| Two pi processes sharing one cwd forking the same transcript (`provider.ts:220` guards only same-process busy sessions; `anchors.jsonl` is global) | sub-project 2 enables `fork:true` without a distinct `cwd` |
| Promoting the kit to a `git:` pi package | the shim and `pi-acct` go two weeks without a breaking change |

## Success criteria

**Precondition.** `~/.pi/agent/claude-sdk.json` sets `pathToClaudeCodeExecutable` to
`bin/claude-for-pi` by absolute path. It currently does **not** — it was restored to
`{maxSessions: 3, idleMinutes: 20}` after the spikes, so the shim is unwired and `pi-acct`
has nothing to point at. Wiring it is implementation step 1; until then every criterion
below is untestable.

1. `pi-acct set work` then `pi -p "…"` bills the work account, confirmed by
   `orgName` from `claude auth status --json` for the resolved directory — not by the
   shim's choice alone, and not by the model's reply.
2. A lane pinned `LANE_ACCOUNT=work` uses work even when the pointer says personal, from
   any nested subdirectory of that lane, with a pdfleap-shaped `.lane-env`.
3. Launching pi from inside a Claude Code session produces **no** headroom rows for the
   sentinel model.
4. `projectsDirectory` is identical across accounts.
5. `smoke.sh` reports `10 of 10`.
6. jCodeMunch answers a query and graphify is listed, from a plain `pi` session.
