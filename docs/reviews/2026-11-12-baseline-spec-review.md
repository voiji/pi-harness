# Baseline spec review — 2026-11-12 (adversarial, Fable)

Reviewer brief: find unsupported claims, assumptions stated as design, unhandled failure
modes, one-fact-one-place violations, vacuous tests, sequencing errors. 10 findings
returned. **Every accepted finding was re-verified directly before the spec changed** —
the commands and their output are recorded here so the next reader does not have to retake
the measurement.

## Accepted and verified

| # | Finding | Verification | Spec change |
|---|---|---|---|
| 1 | Cross-account resume works only because `projects/` is symlinked; `cc-sessions.ts:9` resolves the transcript store from the **pi** process's `CLAUDE_CONFIG_DIR`, auth from the **shim's** — two facts, not one | `readlink ~/.claude-{work,personal}/projects` → both `~/.claude/projects`; all three `realpath` identically | new fact 4 + a Risks section; check 7 asserts `projectsDirectory` identical across accounts |
| 2 | "Login state not checkable offline" is false, and `default` is a logged-out trap | `claude auth status --json` per dir: work → `loggedIn:true`, org `Miquido`; personal → `loggedIn:true`; **`~/.claude` → `loggedIn:false`** | "honest limit" paragraph deleted; `pi-acct set` login-gated; `default` de-blessed; check 6 asserts `orgName` differs |
| 3 | Tier 2 `PI_ACCOUNT` is an env var, so it does not reach tmux-pane children — the same bug one tier down | `broker/server.ts:171` allowlist vs `runtime.ts:227 childEnv()` | **tier removed**; two tiers, both read from disk |
| 4 | "In-flight children keep their account" is false — `drop()`/`sweep()`/`evict()` respawn `claude` routinely | `provider.ts` | semantics restated as "flips on next spawn", with the pinned-lane tension recorded |
| 5 | Scrub list incomplete; a denylist cannot deliver the stated property | `grep -ac` on the real binary: `HTTPS_PROXY` 63, `HTTP_PROXY` 48, `NO_PROXY` 46, `ALL_PROXY` 17, `NODE_OPTIONS` 15, `SSL_CERT_FILE` 16, **`CLAUDE_CODE_OAUTH_TOKEN` 59** | denylist → **allowlist**; check 4 asserts child env ⊆ allowlist |
| 6 | Check 6 (old numbering) cannot attribute headroom rows to pi in the only scenario it exists for — host session writes `client=claude-code` rows to the same log | reasoning confirmed against the spike's own by-eye discrimination on `model=` | sentinel-model discriminator; ambiguity ⇒ SKIPPED |
| 7 | `.lane-env` grammar unspecified; pdfleap writes `export LANE_ACCOUNT=` and ends with `. git-guard.sh`; lanes are **siblings** of the repo so a repo-root pin covers nothing | `lane.sh:90` `$PARENT/pdfleap-$lane`; ~20 live sibling lane dirs; `lane.sh:187-190` `export`-form + sourced guard | grammar specified (parsed, never sourced, charset-validated, duplicates are errors); lane-pin vs project-preference split, the latter deferred |
| 8 | Three derivations of "which accounts exist"; `~/.claude*` glob matches non-directories | `.claude.json`, `.claude.json.backup`, `.recovery` files present | one login-gated, directories-only enumerator used by `set`, `status` and the shim |
| 9 | Unit drift: spec said "2 KB", the variable is `HEADROOM_MIN_TOKENS=2000` (tokens) | zshrc | corrected throughout, incl. the deferral condition |
| 10 | Header claimed "all measured" while some facts were read from source; "would bill `~/.claude`" overclaims the tmux direction | — | facts split into *measured* / *read from source*; claim softened to "uncontrolled" |

## Also folded in from the reviewer's one-liners

- Walk-up logical vs physical: `cc-sessions.ts` uses `realpathSync`, so the shim resolves
  `$PWD` with `pwd -P` before walking — otherwise a symlinked lane is two different cwds
  to the two components.
- Two pi processes in one cwd can fork a transcript another is still writing
  (`provider.ts:220` guards only same-process busy sessions; `anchors.jsonl` is global and
  has no account dimension) — deferred with a condition, sub-project 2 scope.
- Pointer-file torn read fails closed; now stated, with atomic write specified.

## Not changed

Deferral conditions were found sound. Old checks 1, 2 and 4 were found sound as specified.

## Note on process

The reviewer's most valuable finding (#1) was a fact sitting in the owner's own `.zshrc` —
a loop that warns if `~/.claude-*/projects` stops being a symlink — which the first
revision read past. It is the mechanism behind "sessions are local, shared and
account-agnostic", and the spec had turned that property into an unstated dependency.
