# Pi Harness Baseline Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make `pi` run on either Claude subscription account, selected from disk rather than from the environment, so nothing about its inference path depends on who launched it.

**Architecture:** A shim at `pathToClaudeCodeExecutable` resolves the account (lane pin → pointer file), rebuilds the child environment from an allowlist, and `exec`s the real `claude`. `pi-acct` manages the pointer. One shared library owns "which accounts exist" so the shim, `set` and `status` cannot disagree.

**Tech Stack:** POSIX-ish bash (the shim runs on every `claude` spawn, so startup cost matters), `jq`-free JSON reads via `python3`, no package manager, no build step.

**Spec:** [`docs/specs/2026-11-12-pi-harness-baseline-design.md`](../../specs/2026-11-12-pi-harness-baseline-design.md) (revision 2, approved 2026-11-13)

## Global Constraints

- Account name → directory: `<name>` → `$HOME/.claude-<name>`. No lookup table.
- Name charset: `^[A-Za-z0-9][A-Za-z0-9_-]*$`. `default` is rejected explicitly.
- Resolution tiers, first match wins: **1** nearest `.lane-env` declaring `LANE_ACCOUNT`, walking up from `pwd -P`; **2** `$PI_AGENT_DIR/account`. No environment tier — `PI_ACCOUNT` was removed by review.
- Walk bound: stop **before** `$HOME`; never reach `/`.
- `.lane-env` is **parsed, never sourced**. Grammar: `^[[:space:]]*(export[[:space:]]+)?LANE_ACCOUNT=["']?([A-Za-z0-9][A-Za-z0-9_-]*)["']?[[:space:]]*$`. Zero matches ⇒ fall through. Two or more matches ⇒ error, not a coin flip.
- Child environment is an **allowlist**, built from empty: `HOME PATH TERM TMPDIR USER SHELL LANG LC_*`, plus `CLAUDE_* ANTHROPIC_* DISABLE_* MAX_MCP_* MCP_*` as set by the extension, plus the resolved `CLAUDE_CONFIG_DIR`. Never a denylist.
- Failure exit code is **78** (`EX_CONFIG`). The shim never falls back to `~/.claude`.
- The shim does **not** call `claude auth status` (measured 265–411 ms, paid per spawn). Login gating lives in `pi-acct set` and smoke check 6.
- `$PI_AGENT_DIR` defaults to `$HOME/.pi/agent`; every script reads it from the environment so tests can redirect it.
- `HEADROOM_MIN_TOKENS` is **2000 tokens**, not 2 KB.
- Smoke reports counts with a denominator. A skip counts against the denominator; it is never a pass. The exit code is not the verdict.

## File Structure

| File | Responsibility |
|---|---|
| `lib/accounts.sh` | The single enumerator. Name→dir, list, login state, org, projects dir. Sourced by everything. |
| `lib/resolve.sh` | Tier resolution + walk-up + `.lane-env` parsing. Sourced by the shim and `pi-acct get`. |
| `bin/claude-for-pi` | The shim: resolve, build env from allowlist, `exec` real `claude`. |
| `bin/pi-acct` | `get` / `set` / `status`. |
| `policy/APPEND_SYSTEM.md` | Global context file, under 40 lines. |
| `test/lib/assert.sh` | Tiny assert helpers + counters. No framework. |
| `test/fixtures/fake-claude` | Dumps its environment and exits; makes env checks hermetic. |
| `test/smoke.sh` | Runs all 10 checks, prints `N of M`. |
| `install.sh` | Wires `claude-sdk.json`, the jcodemunch MCP server and the graphify symlink. Idempotent. |

`lib/` splits from `bin/` because both executables need the same facts, and the review's finding #8 was three copies of "which accounts exist".

---

### Task 1: Account library and test harness

**Files:**
- Create: `lib/accounts.sh`
- Create: `test/lib/assert.sh`
- Test: `test/unit/accounts.test.sh`

**Interfaces:**
- Consumes: nothing.
- Produces: `acct_dir <name>` → prints `$HOME/.claude-<name>`, exit 1 if name invalid or `default`. `acct_list` → valid account names, one per line, directories only. `acct_json <name> <field>` → prints a field from `claude auth status --json`. `acct_logged_in <name>` → exit 0 if `loggedIn` is true.

- [ ] **Step 1: Write the failing test**

Create `test/unit/accounts.test.sh`:

```bash
#!/usr/bin/env bash
# Hermetic: HOME is redirected to a fixture tree, so no real account is touched.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"

FIXHOME="$(mktemp -d)"
trap 'rm -rf "$FIXHOME"' EXIT
mkdir -p "$FIXHOME/.claude-work" "$FIXHOME/.claude-personal" "$FIXHOME/.claude"
: > "$FIXHOME/.claude.json"            # a file the old glob wrongly matched
: > "$FIXHOME/.claude.json.backup"

HOME="$FIXHOME" . "$ROOT/lib/accounts.sh"

assert_eq "$(HOME=$FIXHOME acct_dir work)" "$FIXHOME/.claude-work" "acct_dir maps by convention"

HOME="$FIXHOME" acct_dir default
assert_status 1 $? "acct_dir rejects the name 'default'"

HOME="$FIXHOME" acct_dir '../etc'
assert_status 1 $? "acct_dir rejects path traversal"

HOME="$FIXHOME" acct_dir 'has space'
assert_status 1 $? "acct_dir rejects invalid charset"

assert_eq "$(HOME=$FIXHOME acct_list | sort | tr '\n' ' ')" "personal work " \
  "acct_list returns directories only, never .claude.json or its backups"

assert_summary
```

Create `test/lib/assert.sh`:

```bash
#!/usr/bin/env bash
# Counters are the verdict. The exit code is not.
ASSERT_PASS=0; ASSERT_FAIL=0; ASSERT_SKIP=0

assert_eq() { # expected actual label
  if [ "$1" = "$2" ]; then ASSERT_PASS=$((ASSERT_PASS+1)); printf '  ok   %s\n' "$3"
  else ASSERT_FAIL=$((ASSERT_FAIL+1)); printf '  FAIL %s\n       expected: %q\n       actual:   %q\n' "$3" "$1" "$2"; fi
}
assert_status() { # expected actual label
  if [ "$1" = "$2" ]; then ASSERT_PASS=$((ASSERT_PASS+1)); printf '  ok   %s\n' "$3"
  else ASSERT_FAIL=$((ASSERT_FAIL+1)); printf '  FAIL %s (expected exit %s, got %s)\n' "$3" "$1" "$2"; fi
}
assert_skip() { ASSERT_SKIP=$((ASSERT_SKIP+1)); printf '  SKIP %s — %s\n' "$1" "$2"; }
assert_summary() {
  local total=$((ASSERT_PASS+ASSERT_FAIL+ASSERT_SKIP))
  printf '%s of %s passed' "$ASSERT_PASS" "$total"
  [ "$ASSERT_SKIP" -gt 0 ] && printf ' (%s skipped — a skip is not a pass)' "$ASSERT_SKIP"
  printf '\n'
  [ "$ASSERT_FAIL" -eq 0 ] && [ "$ASSERT_SKIP" -eq 0 ]
}
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `bash test/unit/accounts.test.sh`
Expected: FAIL — `lib/accounts.sh: No such file or directory`

- [ ] **Step 3: Write the minimal implementation**

Create `lib/accounts.sh`:

```bash
#!/usr/bin/env bash
# The single source of "which accounts exist". The shim, pi-acct set and
# pi-acct status all call this; three copies is what review finding #8 was.
ACCT_NAME_RE='^[A-Za-z0-9][A-Za-z0-9_-]*$'

acct_dir() { # <name> -> path, or exit 1
  local n="${1-}"
  [[ "$n" =~ $ACCT_NAME_RE ]] || return 1
  # ~/.claude is loggedIn:false on this machine; a blessed name for it would
  # pass a directory check and fail at the first API call. See spec fact 5.
  [ "$n" = "default" ] && return 1
  printf '%s/.claude-%s\n' "$HOME" "$n"
}

acct_list() { # valid names whose directory exists; directories only
  local d n
  for d in "$HOME"/.claude-*; do
    [ -d "$d" ] || continue          # skips .claude.json, .claude.json.backup, *.recovery
    n="${d##*/.claude-}"
    [[ "$n" =~ $ACCT_NAME_RE ]] || continue
    printf '%s\n' "$n"
  done
}

acct_json() { # <name> <field> -> value ('' if unavailable)
  local dir; dir="$(acct_dir "$1")" || return 1
  CLAUDE_CONFIG_DIR="$dir" claude auth status --json 2>/dev/null | python3 -c '
import json,sys
try: print(json.load(sys.stdin).get(sys.argv[1], "") or "")
except Exception: print("")
' "$2"
}

acct_logged_in() { [ "$(acct_json "$1" loggedIn)" = "True" ]; }
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `bash test/unit/accounts.test.sh`
Expected: `5 of 5 passed`

- [ ] **Step 5: Commit**

```bash
git add lib/accounts.sh test/lib/assert.sh test/unit/accounts.test.sh
git commit -m "Add the single account enumerator, directories only

Review finding #8: 'which accounts exist' was computed in three places and
the ~/.claude* glob matched .claude.json and two .recovery files. One
function, directories only, with 'default' rejected because ~/.claude
reports loggedIn:false and would fail at the first API call.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 2: Tier resolution, walk-up, and `.lane-env` parsing

**Files:**
- Create: `lib/resolve.sh`
- Test: `test/unit/resolve.test.sh`

**Interfaces:**
- Consumes: `acct_dir` from `lib/accounts.sh`.
- Produces: `lane_pin_parse <file>` → prints the account name; exit 2 on duplicate or malformed `LANE_ACCOUNT`; exit 1 if absent. `lane_pin_find <startdir>` → prints the path of the nearest `.lane-env` declaring `LANE_ACCOUNT`, walking up, stopping before `$HOME`; exit 1 if none. `resolve_account <startdir>` → prints three tab-separated fields `name<TAB>tier<TAB>source`, where tier is `lane` or `pointer`; exit 78 if unresolved.

- [ ] **Step 1: Write the failing test**

Create `test/unit/resolve.test.sh`:

```bash
#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"

FIXHOME="$(mktemp -d)"; trap 'rm -rf "$FIXHOME"' EXIT
export HOME="$FIXHOME"
export PI_AGENT_DIR="$FIXHOME/.pi/agent"
mkdir -p "$PI_AGENT_DIR" "$FIXHOME/.claude-work" "$FIXHOME/.claude-personal"
. "$ROOT/lib/accounts.sh"; . "$ROOT/lib/resolve.sh"

# pdfleap-shaped lane file: 'export' prefix, and a sourced guard on the last
# line that must never execute. See spec fact 7.
LANE="$FIXHOME/proj-lanea"; mkdir -p "$LANE/src/deep"
cat > "$LANE/.lane-env" <<EOF
export LANE=lanea
export E2E_PORT=3217
export LANE_ACCOUNT=work
export PS1="[lanea] \$PS1"
. $LANE/boom.sh
EOF
echo 'echo DETONATED > "$FIXHOME/boom.marker"' > "$LANE/boom.sh"

assert_eq "$(lane_pin_parse "$LANE/.lane-env")" "work" "parses the pdfleap 'export LANE_ACCOUNT=' form"
assert_eq "$([ -e "$FIXHOME/boom.marker" ] && echo yes || echo no)" "no" \
  "the lane file is parsed, never sourced"

printf 'LANE_ACCOUNT=personal\n' > "$FIXHOME/bare.env"
assert_eq "$(lane_pin_parse "$FIXHOME/bare.env")" "personal" "parses the bare form too"

printf 'LANE_ACCOUNT=../../etc\n' > "$FIXHOME/bad.env"
lane_pin_parse "$FIXHOME/bad.env" >/dev/null 2>&1
assert_status 2 $? "refuses path traversal in the pin"

printf 'LANE_ACCOUNT=work\nexport LANE_ACCOUNT=personal\n' > "$FIXHOME/dup.env"
lane_pin_parse "$FIXHOME/dup.env" >/dev/null 2>&1
assert_status 2 $? "two LANE_ACCOUNT lines is an error, not a coin flip"

assert_eq "$(lane_pin_find "$LANE/src/deep")" "$LANE/.lane-env" \
  "walks up from a nested subdirectory to the lane root"

# $HOME is an exclusive bound: a stray pin there must pin nothing.
printf 'LANE_ACCOUNT=work\n' > "$FIXHOME/.lane-env"
mkdir -p "$FIXHOME/loose"
lane_pin_find "$FIXHOME/loose" >/dev/null 2>&1
assert_status 1 $? "stops before \$HOME, so a stray home pin pins nothing"

printf 'personal\n' > "$PI_AGENT_DIR/account"
assert_eq "$(resolve_account "$LANE/src/deep" | cut -f1-2 | tr '\t' ' ')" "work lane" \
  "tier 1 beats tier 2"
assert_eq "$(resolve_account "$FIXHOME/loose" | cut -f1-2 | tr '\t' ' ')" "personal pointer" \
  "tier 2 wins when no pin applies"

rm -f "$PI_AGENT_DIR/account"
resolve_account "$FIXHOME/loose" >/dev/null 2>&1
assert_status 78 $? "fails closed with EX_CONFIG, never falls back to ~/.claude"

assert_summary
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `bash test/unit/resolve.test.sh`
Expected: FAIL — `lib/resolve.sh: No such file or directory`

- [ ] **Step 3: Write the minimal implementation**

Create `lib/resolve.sh`:

```bash
#!/usr/bin/env bash
# Resolution is two tiers, both read from disk. PI_ACCOUNT was removed by
# review: an env var does not reach pi-actors' tmux-pane children, which is
# the exact silent environment-dependence this design exists to remove.
PIN_RE='^[[:space:]]*(export[[:space:]]+)?LANE_ACCOUNT=["'"'"']?([A-Za-z0-9][A-Za-z0-9_-]*)["'"'"']?[[:space:]]*$'
PIN_ANY='^[[:space:]]*(export[[:space:]]+)?LANE_ACCOUNT='

lane_pin_parse() { # <file> -> name | 1 absent | 2 malformed/duplicate
  local f="${1-}" n matches
  [ -f "$f" ] || return 1
  matches="$(grep -cE "$PIN_ANY" "$f" 2>/dev/null || true)"
  [ "${matches:-0}" -eq 0 ] && return 1
  [ "$matches" -gt 1 ] && return 2          # ambiguity is an error
  n="$(sed -nE "s/$PIN_RE/\2/p" "$f")"
  [ -n "$n" ] || return 2                   # present but malformed, e.g. ../../etc
  printf '%s\n' "$n"
}

lane_pin_find() { # <startdir> -> path of nearest .lane-env declaring a pin
  # pwd -P: cc-sessions.ts resolves with realpathSync, so a symlinked lane
  # would otherwise be two different cwds to the two components.
  local d; d="$(cd "${1-$PWD}" 2>/dev/null && pwd -P)" || return 1
  local home; home="$(cd "$HOME" 2>/dev/null && pwd -P)" || home="$HOME"
  while [ -n "$d" ] && [ "$d" != "/" ] && [ "$d" != "$home" ]; do
    if lane_pin_parse "$d/.lane-env" >/dev/null 2>&1; then
      printf '%s\n' "$d/.lane-env"; return 0
    fi
    d="$(dirname "$d")"
  done
  return 1
}

resolve_account() { # <startdir> -> name<TAB>tier<TAB>source | 78
  local start="${1-$PWD}" pin name
  local agent="${PI_AGENT_DIR:-$HOME/.pi/agent}"
  if pin="$(lane_pin_find "$start")"; then
    name="$(lane_pin_parse "$pin")" || return 78
    acct_dir "$name" >/dev/null || return 78
    printf '%s\t%s\t%s\n' "$name" "lane" "$pin"; return 0
  fi
  if [ -r "$agent/account" ]; then
    name="$(head -1 "$agent/account" | tr -d '[:space:]')"
    [ -n "$name" ] || return 78
    acct_dir "$name" >/dev/null || return 78
    printf '%s\t%s\t%s\n' "$name" "pointer" "$agent/account"; return 0
  fi
  return 78
}
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `bash test/unit/resolve.test.sh`
Expected: `10 of 10 passed`

- [ ] **Step 5: Commit**

```bash
git add lib/resolve.sh test/unit/resolve.test.sh
git commit -m "Resolve the account from disk: lane pin, then pointer

Parsed and never sourced: pdfleap's .lane-env ends with a sourced
git-guard.sh, so sourcing it would execute a git guard inside the shim.
The test asserts a planted detonator never fires.

\$HOME is an exclusive walk bound so one stray file cannot pin every lane
on the machine, and pwd -P matches cc-sessions.ts's realpathSync.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 3: The shim — allowlist environment, fail closed, exec

**Files:**
- Create: `bin/claude-for-pi`
- Create: `test/fixtures/fake-claude`
- Test: `test/unit/shim.test.sh`

**Interfaces:**
- Consumes: `resolve_account` from `lib/resolve.sh`, `acct_dir` from `lib/accounts.sh`.
- Produces: an executable that `exec`s `$PI_HARNESS_CLAUDE_BIN` (default: the first `claude` on `PATH` that is not this shim) with a rebuilt environment. Exit 78 on unresolved account.

- [ ] **Step 1: Write the failing test**

Create `test/fixtures/fake-claude`:

```bash
#!/usr/bin/env bash
# Stands in for the real claude so env assertions need no network.
# The sentinel makes a live run distinguishable from no run at all: without it,
# every "variable X is absent" assertion passes on empty output.
echo "PI_HARNESS_SENTINEL=ran"
env | sort
```

Create `test/unit/shim.test.sh`:

```bash
#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"

FIXHOME="$(mktemp -d)"; trap 'rm -rf "$FIXHOME"' EXIT
export HOME="$FIXHOME"
export PI_AGENT_DIR="$FIXHOME/.pi/agent"
mkdir -p "$PI_AGENT_DIR" "$FIXHOME/.claude-work" "$FIXHOME/work/sub"
printf 'work\n' > "$PI_AGENT_DIR/account"
chmod +x "$ROOT/test/fixtures/fake-claude"
export PI_HARNESS_CLAUDE_BIN="$ROOT/test/fixtures/fake-claude"

# Launch from a deliberately polluted environment — every one of these is a
# real injection vector verified against the claude binary (spec fact 11).
POLLUTED="$(cd "$FIXHOME/work" && \
  https_proxy=http://127.0.0.1:9801 HTTPS_PROXY=http://127.0.0.1:9801 \
  http_proxy=http://127.0.0.1:9801 NO_PROXY=x ALL_PROXY=socks://y \
  NODE_OPTIONS=--inspect SSL_CERT_FILE=/tmp/x NODE_EXTRA_CA_CERTS=/tmp/ca.pem \
  ANTHROPIC_BASE_URL=http://127.0.0.1:9801 ANTHROPIC_CUSTOM_HEADERS='X-H: 1' \
  CLAUDE_CODE_OAUTH_TOKEN=sk-leak CLAUDE_CONFIG_DIR=/wrong/dir \
  POWERNAP_HOME=/tmp/pn FIGMA_API_TOKEN=secret \
  bash "$ROOT/bin/claude-for-pi")"

# GATE: every assertion below is an ABSENCE assertion, and absence proves nothing
# unless the scan itself is citable. With the shim missing, $POLLUTED is empty and
# all of them pass vacuously (measured: 14 of 16 green with no implementation).
# So prove the child actually ran before trusting what is not in its environment.
assert_eq "$(printf '%s\n' "$POLLUTED" | grep -c '^PI_HARNESS_SENTINEL=ran$' || true)" "1" \
  "the fake claude actually ran (gates every absence assertion below)"

for v in https_proxy HTTPS_PROXY http_proxy NO_PROXY ALL_PROXY NODE_OPTIONS \
         SSL_CERT_FILE NODE_EXTRA_CA_CERTS ANTHROPIC_BASE_URL \
         ANTHROPIC_CUSTOM_HEADERS CLAUDE_CODE_OAUTH_TOKEN POWERNAP_HOME \
         FIGMA_API_TOKEN; do
  assert_eq "$(printf '%s\n' "$POLLUTED" | grep -c "^$v=" || true)" "0" \
    "allowlist drops inherited $v"
done

assert_eq "$(printf '%s\n' "$POLLUTED" | sed -n 's/^CLAUDE_CONFIG_DIR=//p')" \
  "$FIXHOME/.claude-work" "resolved CLAUDE_CONFIG_DIR replaces the inherited one"

# The allowlist must be closed: nothing outside it may appear. This is what
# makes the check catch variables nobody has thought of yet.
UNEXPECTED="$(printf '%s\n' "$POLLUTED" | cut -d= -f1 | grep -vxE \
  'HOME|PATH|TERM|TMPDIR|USER|SHELL|LANG|LC_.*|PWD|SHLVL|_|CLAUDE_.*|ANTHROPIC_.*|DISABLE_.*|MAX_MCP_.*|MCP_.*' || true)"
assert_eq "$UNEXPECTED" "" "child env is a subset of the allowlist"

rm -f "$PI_AGENT_DIR/account"
( cd "$FIXHOME/work" && bash "$ROOT/bin/claude-for-pi" >/dev/null 2>&1 )
assert_status 78 $? "unresolved account exits 78 without exec"

assert_summary
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `bash test/unit/shim.test.sh`
Expected: FAIL — `bin/claude-for-pi: No such file or directory`

- [ ] **Step 3: Write the minimal implementation**

Create `bin/claude-for-pi`:

```bash
#!/usr/bin/env bash
# Stands between pi-claude-subscription and the real claude. Because it
# exec()s, it keeps its own PID and is the attach point for measurement.
#
# It does NOT run `claude auth status`: measured 265-411 ms, and the
# extension respawns claude on drop/sweep/evict, so that cost would be paid
# on every spawn in every lane. The login gate lives in `pi-acct set`.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/../lib/accounts.sh"
. "$HERE/../lib/resolve.sh"

if ! RESOLVED="$(resolve_account "$PWD")"; then
  cat >&2 <<EOF
claude-for-pi: no account resolved (exit 78)
  cwd:     $PWD
  tier 1:  no .lane-env declaring LANE_ACCOUNT between here and \$HOME
  tier 2:  no readable ${PI_AGENT_DIR:-$HOME/.pi/agent}/account
  fix:     pi-acct set <name>     (pi-acct status lists valid names)
Refusing to fall back to ~/.claude.
EOF
  exit 78
fi
NAME="$(printf '%s' "$RESOLVED" | cut -f1)"
TIER="$(printf '%s' "$RESOLVED" | cut -f2)"
DIR="$(acct_dir "$NAME")"

if [ -n "${CLAUDE_CONFIG_DIR:-}" ] && [ "$CLAUDE_CONFIG_DIR" != "$DIR" ]; then
  printf 'claude-for-pi: ignoring inherited CLAUDE_CONFIG_DIR=%s; using %s (tier: %s)\n' \
    "$CLAUDE_CONFIG_DIR" "$DIR" "$TIER" >&2
fi

REAL="${PI_HARNESS_CLAUDE_BIN:-}"
if [ -z "$REAL" ]; then
  # Any claude on PATH that is not this shim.
  while IFS= read -r cand; do
    [ "$(cd "$(dirname "$cand")" && pwd -P)/$(basename "$cand")" = "$HERE/$(basename "$0")" ] && continue
    REAL="$cand"; break
  done < <(type -ap claude)
fi
[ -x "$REAL" ] || { printf 'claude-for-pi: no real claude binary found (exit 78)\n' >&2; exit 78; }

# Allowlist, not denylist. Built from empty so variables nobody has thought
# of yet are dropped by construction. Review finding #5.
ALLOW=(HOME PATH TERM TMPDIR USER SHELL LANG)
ENVARGS=()
for v in "${ALLOW[@]}"; do
  [ -n "${!v:-}" ] && ENVARGS+=("$v=${!v}")
done
while IFS='=' read -r k _; do
  case "$k" in
    LC_*|CLAUDE_*|ANTHROPIC_*|DISABLE_*|MAX_MCP_*|MCP_*) ENVARGS+=("$k=${!k}") ;;
  esac
done < <(env)
ENVARGS+=("CLAUDE_CONFIG_DIR=$DIR")

exec env -i "${ENVARGS[@]}" "$REAL" "$@"
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `bash test/unit/shim.test.sh`
Expected: `16 of 16 passed`

- [ ] **Step 5: Commit**

```bash
chmod +x bin/claude-for-pi test/fixtures/fake-claude
git add bin/claude-for-pi test/fixtures/fake-claude test/unit/shim.test.sh
git commit -m "Add the shim: allowlist env, resolved account, fail closed

The environment is rebuilt from empty rather than scrubbed. A denylist
missed HTTPS_PROXY, ALL_PROXY, NODE_OPTIONS, SSL_CERT_FILE and
CLAUDE_CODE_OAUTH_TOKEN (59 refs in the binary) -- the last of which
overrides the config-dir login and can bill an account no tier selected.

The test asserts the child env is a SUBSET of the allowlist, so a new
injection vector fails the check without anyone updating a list.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 4: `pi-acct` — get, set, status

**Files:**
- Create: `bin/pi-acct`
- Test: `test/unit/pi-acct.test.sh`

**Interfaces:**
- Consumes: `acct_dir`, `acct_list`, `acct_json`, `acct_logged_in`, `resolve_account`.
- Produces: `pi-acct [get]` prints `name (tier: <tier>, source: <path>)`. `pi-acct set <name>` writes `$PI_AGENT_DIR/account` atomically; exit 1 if the name is invalid or `loggedIn` is false. `pi-acct status` prints one row per account: name, active marker, logged-in, org, projects dir.

- [ ] **Step 1: Write the failing test**

Create `test/unit/pi-acct.test.sh`:

```bash
#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"

FIXHOME="$(mktemp -d)"; trap 'rm -rf "$FIXHOME"' EXIT
export HOME="$FIXHOME"; export PI_AGENT_DIR="$FIXHOME/.pi/agent"
mkdir -p "$PI_AGENT_DIR" "$FIXHOME/.claude-work" "$FIXHOME/lane/sub"

# Stub the login probe so this test stays offline and deterministic.
STUB="$FIXHOME/stub"; mkdir -p "$STUB"
cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
case "$CLAUDE_CONFIG_DIR" in
  *-work) echo '{"loggedIn":true,"orgName":"Acme","projectsDirectory":"/shared/projects"}';;
  *)      echo '{"loggedIn":false,"orgName":"","projectsDirectory":""}';;
esac
EOF
chmod +x "$STUB/claude"; export PATH="$STUB:$PATH"

bash "$ROOT/bin/pi-acct" set work
assert_status 0 $? "set accepts a logged-in account"
assert_eq "$(cat "$PI_AGENT_DIR/account")" "work" "set writes the pointer"

mkdir -p "$FIXHOME/.claude-stale"
bash "$ROOT/bin/pi-acct" set stale >/dev/null 2>&1
assert_status 1 $? "set refuses an account whose directory exists but is logged out"
assert_eq "$(cat "$PI_AGENT_DIR/account")" "work" "a refused set leaves the pointer untouched"

bash "$ROOT/bin/pi-acct" set default >/dev/null 2>&1
assert_status 1 $? "set refuses the name 'default'"

assert_eq "$(cd "$FIXHOME/lane" && bash "$ROOT/bin/pi-acct" get | cut -d' ' -f1)" "work" \
  "get reports the resolved name"
assert_eq "$(cd "$FIXHOME/lane" && bash "$ROOT/bin/pi-acct" get | grep -c 'tier: pointer')" "1" \
  "get names the tier that decided"

printf 'export LANE_ACCOUNT=work\n' > "$FIXHOME/lane/.lane-env"
assert_eq "$(cd "$FIXHOME/lane/sub" && bash "$ROOT/bin/pi-acct" get | grep -c "$FIXHOME/lane/.lane-env")" "1" \
  "get prints the .lane-env path it used, so a stale parent pin is visible"

assert_eq "$(bash "$ROOT/bin/pi-acct" status | grep -c '^work .*Acme')" "1" \
  "status reports org per account"

assert_summary
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `bash test/unit/pi-acct.test.sh`
Expected: FAIL — `bin/pi-acct: No such file or directory`

- [ ] **Step 3: Write the minimal implementation**

Create `bin/pi-acct`:

```bash
#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/../lib/accounts.sh"
. "$HERE/../lib/resolve.sh"
AGENT="${PI_AGENT_DIR:-$HOME/.pi/agent}"

cmd_get() {
  local r; r="$(resolve_account "$PWD")" || {
    printf 'no account resolved (exit 78). try: pi-acct set <name>\n' >&2; exit 78; }
  printf '%s (tier: %s, source: %s)\n' "$(cut -f1 <<<"$r")" "$(cut -f2 <<<"$r")" "$(cut -f3 <<<"$r")"
}

cmd_set() {
  local n="${1-}"
  acct_dir "$n" >/dev/null || { printf 'pi-acct: invalid account name %q\n' "$n" >&2; cmd_status >&2; exit 1; }
  [ -d "$(acct_dir "$n")" ] || { printf 'pi-acct: no such directory: %s\n' "$(acct_dir "$n")" >&2; exit 1; }
  # Login is gated here, where it is paid once and a human sees the result.
  acct_logged_in "$n" || { printf 'pi-acct: %s is not logged in. run: CLAUDE_CONFIG_DIR=%s claude /login\n' "$n" "$(acct_dir "$n")" >&2; exit 1; }
  mkdir -p "$AGENT"
  printf '%s\n' "$n" > "$AGENT/account.tmp$$" && mv -f "$AGENT/account.tmp$$" "$AGENT/account"
  printf 'active account: %s\n' "$n"
  printf 'note: takes effect on the next claude spawn; lanes pinned via .lane-env do not move.\n'
}

cmd_status() {
  local n active; active="$( [ -r "$AGENT/account" ] && head -1 "$AGENT/account" | tr -d '[:space:]' || true)"
  printf '%-12s %-8s %-10s %-28s %s\n' NAME ACTIVE LOGGED-IN ORG PROJECTS
  for n in $(acct_list); do
    printf '%-12s %-8s %-10s %-28s %s\n' "$n" \
      "$([ "$n" = "$active" ] && echo '*' || echo '')" \
      "$(acct_json "$n" loggedIn)" "$(acct_json "$n" orgName)" "$(acct_json "$n" projectsDirectory)"
  done
}

case "${1-get}" in
  get|'') cmd_get ;;
  set) shift; cmd_set "${1-}" ;;
  status) cmd_status ;;
  *) printf 'usage: pi-acct [get|set <name>|status]\n' >&2; exit 2 ;;
esac
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `bash test/unit/pi-acct.test.sh`
Expected: `9 of 9 passed` (nine assertions: set accepts, pointer written, set refuses
logged-out, pointer untouched after refusal, set refuses `default`, get name, get tier,
get lane-env path, status org)

- [ ] **Step 5: Commit**

```bash
chmod +x bin/pi-acct
git add bin/pi-acct test/unit/pi-acct.test.sh
git commit -m "Add pi-acct: get names the deciding tier, set gates on login

set refuses an account that is logged out rather than one whose directory
is missing -- ~/.claude exists and reports loggedIn:false, which is the
trap the old directory-exists check would have walked into.

get prints the .lane-env path it used, so a stale pin in a parent
directory is visible rather than silently winning.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 5: Wiring — `claude-sdk.json`, jcodemunch MCP, graphify skill

**Files:**
- Create: `install.sh`
- Test: `test/unit/install.test.sh`

**Interfaces:**
- Consumes: nothing from earlier tasks at runtime.
- Produces: `install.sh` — idempotent; sets `pathToClaudeCodeExecutable` to the absolute path of `bin/claude-for-pi`, preserving `maxSessions` and `idleMinutes`; registers the jcodemunch MCP server; symlinks graphify.

- [ ] **Step 1: Write the failing test**

Create `test/unit/install.test.sh`:

```bash
#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"

FIXHOME="$(mktemp -d)"; trap 'rm -rf "$FIXHOME"' EXIT
export HOME="$FIXHOME"; export PI_AGENT_DIR="$FIXHOME/.pi/agent"
mkdir -p "$PI_AGENT_DIR" "$FIXHOME/.claude/skills/graphify"
printf '{"maxSessions":3,"idleMinutes":20}\n' > "$PI_AGENT_DIR/claude-sdk.json"
export PI_HARNESS_SKIP_MCP=1   # `pi mcp add` is exercised live in smoke, not here

bash "$ROOT/install.sh" >/dev/null
assert_eq "$(python3 -c "import json;print(json.load(open('$PI_AGENT_DIR/claude-sdk.json'))['pathToClaudeCodeExecutable'])")" \
  "$ROOT/bin/claude-for-pi" "install points claude-sdk.json at the shim by absolute path"
assert_eq "$(python3 -c "import json;print(json.load(open('$PI_AGENT_DIR/claude-sdk.json'))['maxSessions'])")" \
  "3" "install preserves existing keys"
assert_eq "$([ -L "$PI_AGENT_DIR/skills/graphify" ] && echo yes || echo no)" "yes" \
  "install symlinks the graphify skill"

bash "$ROOT/install.sh" >/dev/null
assert_status 0 $? "install is idempotent"

assert_summary
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `bash test/unit/install.test.sh`
Expected: FAIL — `install.sh: No such file or directory`

- [ ] **Step 3: Write the minimal implementation**

Create `install.sh`:

```bash
#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AGENT="${PI_AGENT_DIR:-$HOME/.pi/agent}"
mkdir -p "$AGENT/skills"

SHIM="$ROOT/bin/claude-for-pi"
python3 - "$AGENT/claude-sdk.json" "$SHIM" <<'PY'
import json, os, sys
path, shim = sys.argv[1], sys.argv[2]
cfg = {}
if os.path.exists(path):
    try: cfg = json.load(open(path))
    except Exception: cfg = {}
cfg.setdefault("maxSessions", 3); cfg.setdefault("idleMinutes", 20)
cfg["pathToClaudeCodeExecutable"] = shim          # absolute: pi resolves no relative paths here
tmp = path + ".tmp"
json.dump(cfg, open(tmp, "w"), indent=2); os.replace(tmp, path)
print(f"claude-sdk.json -> {shim}")
PY

SRC="$HOME/.claude/skills/graphify"
if [ -d "$SRC" ] && [ ! -e "$AGENT/skills/graphify" ]; then
  ln -s "$SRC" "$AGENT/skills/graphify"; echo "linked graphify"
fi

if [ -z "${PI_HARNESS_SKIP_MCP:-}" ]; then
  pi mcp list 2>/dev/null | grep -q jcodemunch || pi mcp add jcodemunch -- uvx jcodemunch-mcp
  echo "jcodemunch registered"
fi
echo "install complete. next: pi-acct set <name>"
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `bash test/unit/install.test.sh`
Expected: `4 of 4 passed`

- [ ] **Step 5: Commit**

```bash
chmod +x install.sh
git add install.sh test/unit/install.test.sh
git commit -m "Add idempotent install: shim path, jcodemunch, graphify

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 6: `test/smoke.sh` — all ten checks, with the live ones gated

**Files:**
- Create: `test/smoke.sh`
- Modify: `README.md`

**Interfaces:**
- Consumes: every unit test file; `acct_json`; `install.sh`.
- Produces: `test/smoke.sh [--offline]` — prints per-check lines and a final `N of M`.

- [ ] **Step 1: Write the failing test**

There is no test-of-the-test; the check is that `--offline` reports a full denominator. Create `test/smoke.sh`:

```bash
#!/usr/bin/env bash
# Checks 1-5 are offline and gate every change. 6-10 need the real accounts.
# A skip counts against the denominator; it is never a pass.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/lib/accounts.sh"
OFFLINE=0; [ "${1-}" = "--offline" ] && OFFLINE=1
SENTINEL="${PI_HARNESS_SENTINEL_MODEL:-claude-haiku-4-5}"

run_unit() { # <label> <file>
  if bash "$2" >/tmp/smoke.$$.log 2>&1; then ASSERT_PASS=$((ASSERT_PASS+1)); printf '  ok   %s\n' "$1"
  else ASSERT_FAIL=$((ASSERT_FAIL+1)); printf '  FAIL %s\n' "$1"; sed 's/^/       /' /tmp/smoke.$$.log; fi
  rm -f /tmp/smoke.$$.log
}

echo "offline checks"
# One row per test FILE. Running resolve.test.sh twice (once as "tiers", once as
# "grammar") would inflate the denominator by one while testing nothing new --
# exactly the unearned green the spec's verdict discipline forbids.
run_unit "1-3  resolution, walk-up, .lane-env grammar" "$ROOT/test/unit/resolve.test.sh"
run_unit "4-5  allowlist env and fail-closed"       "$ROOT/test/unit/shim.test.sh"
run_unit "     account enumeration"                 "$ROOT/test/unit/accounts.test.sh"
run_unit "     pi-acct behaviour"                   "$ROOT/test/unit/pi-acct.test.sh"
run_unit "     install idempotence"                 "$ROOT/test/unit/install.test.sh"

if [ "$OFFLINE" = "1" ]; then assert_summary; exit $?; fi

echo "live checks"
mapfile -t ACCTS < <(acct_list)
if [ "${#ACCTS[@]}" -lt 2 ]; then
  assert_skip "6 org differs between accounts" "need 2 accounts, found ${#ACCTS[@]}"
  assert_skip "7 shared projects store" "need 2 accounts"
else
  o1="$(acct_json "${ACCTS[0]}" orgName)"; o2="$(acct_json "${ACCTS[1]}" orgName)"
  assert_eq "$([ -n "$o1" ] && [ "$o1" != "$o2" ] && echo differ || echo same)" "differ" \
    "6 orgName differs between ${ACCTS[0]} and ${ACCTS[1]}"
  p1="$(acct_json "${ACCTS[0]}" projectsDirectory)"; p2="$(acct_json "${ACCTS[1]}" projectsDirectory)"
  assert_eq "$p1" "$p2" "7 projectsDirectory identical (shared-store invariant, spec fact 4)"
fi

# Check 9 must be able to attribute rows to pi. Record the log length first,
# then assert no rows for the sentinel model appear in the delta.
HRLOG="$HOME/.headroom/logs/proxy.log"
HR_OK=0; HR_BEFORE=0
if pgrep -f 'headroom.*proxy' >/dev/null 2>&1 && [ -r "$HRLOG" ]; then
  HR_OK=1; HR_BEFORE="$(wc -l < "$HRLOG")"
fi

for a in "${ACCTS[@]}"; do
  out="$(cd "$ROOT" && PI_ACCOUNT_UNUSED=1 pi -p --no-session --model "claude-sdk/$SENTINEL" \
        "Reply with exactly SMOKEOK and nothing else." 2>&1 | tail -1)"
  assert_eq "$out" "SMOKEOK" "8 live call on $a returns the expected text"
done

if [ "$HR_OK" = "1" ]; then
  hits="$(tail -n "+$((HR_BEFORE+1))" "$HRLOG" | grep -c "model=$SENTINEL" || true)"
  if tail -n "+$((HR_BEFORE+1))" "$HRLOG" | grep -q "model=$SENTINEL.*msgs=[0-9]\{3,\}"; then
    assert_skip "9 headroom attribution" "host session also used $SENTINEL; cannot attribute"
  else
    assert_eq "$hits" "0" "9 no headroom rows for sentinel model $SENTINEL"
  fi
else
  assert_skip "9 headroom attribution" "headroom proxy not running; 'no rows' would be vacuous"
fi

assert_eq "$(pi mcp list 2>/dev/null | grep -c jcodemunch)" "1" "10 jcodemunch registered"
assert_summary
```

- [ ] **Step 2: Run it offline to verify the denominator**

Run: `bash test/smoke.sh --offline`
Expected: `5 of 5 passed`

- [ ] **Step 3: Wire it up and run live**

Run: `bash install.sh && bash test/smoke.sh`
Expected: `10 of 10 passed`, or an explicit `SKIP` line naming why — never a silent pass.

- [ ] **Step 4: Record the result in the README**

Append to `README.md`:

```markdown
## Verifying

- `bash test/smoke.sh --offline` — 5 checks, no API calls, gates every change.
- `bash test/smoke.sh` — adds the live account, shared-store, billing-route and MCP checks.

A skip counts against the denominator. The exit code is not the verdict; the counts are.
```

- [ ] **Step 5: Commit**

```bash
chmod +x test/smoke.sh
git add test/smoke.sh README.md
git commit -m "Add the smoke suite: counts with a denominator, skips are not passes

Check 9 asserts the headroom proxy is running before concluding 'no rows',
and skips when the host session used the sentinel model too -- with the
proxy down or the model shared, the check would pass vacuously.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 7: `APPEND_SYSTEM.md` and the billing-route re-verification

**Files:**
- Create: `policy/APPEND_SYSTEM.md`
- Modify: `install.sh`

**Interfaces:**
- Consumes: `install.sh` from Task 5, `test/smoke.sh` from Task 6.
- Produces: a policy file under 40 lines, linked into `$PI_AGENT_DIR/APPEND_SYSTEM.md`.

- [ ] **Step 1: Capture the pre-change baseline**

Run: `bash test/smoke.sh` and record the `N of M` line. This is the known-good billing route before any prompt change. The spec's Risks section: the extension's README documents a real `400 Third-party apps now draw from your extra usage` caused by prompt shape, so a prompt change without a before/after reading is unmeasured.

- [ ] **Step 2: Write the policy file**

Create `policy/APPEND_SYSTEM.md` (keep under 40 lines — the cap is a billing-route precaution, not style):

```markdown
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
```

- [ ] **Step 3: Link it from install.sh**

Add to `install.sh`, before the final `echo`:

```bash
if [ ! -e "$AGENT/APPEND_SYSTEM.md" ]; then
  ln -s "$ROOT/policy/APPEND_SYSTEM.md" "$AGENT/APPEND_SYSTEM.md"; echo "linked APPEND_SYSTEM.md"
fi
```

- [ ] **Step 4: Verify discovery, then re-verify the billing route**

Run: `bash install.sh && pi -p --no-session --model claude-sdk/claude-haiku-4-5 "Reply with the first word of your Navigation policy section, or NONE if you have no such section."`

Expected: the model names the policy. If it answers `NONE`, pi does not auto-discover `APPEND_SYSTEM.md` (the spec flags this as unverified) — in that case add `--append-system-prompt "$ROOT/policy/APPEND_SYSTEM.md"` to a thin `bin/pi-hub` launcher and retest. **Do not assume discovery works.**

Then run: `bash test/smoke.sh`
Expected: the same `N of M` as Step 1. A regression in checks 8 or 9 means the prompt change moved the billing route — revert the policy file and report, do not iterate blindly.

- [ ] **Step 5: Commit**

```bash
git add policy/APPEND_SYSTEM.md install.sh
git commit -m "Add the global policy file, capped at 40 lines

The cap is a billing-route precaution: the extension's README records a
400 'Third-party apps now draw from your extra usage' caused by prompt
shape, so smoke checks 8 and 9 are re-read before and after this change
rather than assumed unaffected.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

## Self-Review

**Spec coverage.** Every spec section maps to a task: resolution tiers and walk bounds → Task 2; `.lane-env` grammar → Task 2; allowlist → Task 3; fail-closed and the ignored-`CLAUDE_CONFIG_DIR` warning → Task 3; `pi-acct` with its login gate and tier attribution → Task 4; name convention and the `default` rejection → Task 1; wiring → Task 5; all ten smoke checks → Task 6; `APPEND_SYSTEM.md` and the prompt-shape precaution → Task 7. The shared-`projects/` invariant (fact 4) is check 7 in Task 6. The switch-semantics note surfaces in `pi-acct set`'s output in Task 4.

**Deliberately not covered**, all deferred in the spec with conditions: usage-limit detection, `maxSpawns`, project-level account preference, rewriting pins on a limit, the two-pi-processes-one-cwd fork hazard.

**Placeholder scan.** No `TBD`/`TODO`. Every code step carries runnable content. Task 7 Step 4 has a branch rather than a placeholder — the branch condition and both arms are stated, because whether pi discovers `APPEND_SYSTEM.md` is genuinely unknown and the spec says so.

**Type consistency.** `acct_dir`, `acct_list`, `acct_json`, `acct_logged_in` (Task 1) are used under those names in Tasks 2, 4 and 6. `lane_pin_parse`, `lane_pin_find`, `resolve_account` (Task 2) are used under those names in Tasks 3 and 4. `resolve_account`'s three-field tab-separated contract is consumed identically by the shim (Task 3) and `pi-acct get` (Task 4). `PI_AGENT_DIR` and `PI_HARNESS_CLAUDE_BIN` are read consistently throughout.

**One risk the plan carries knowingly.** Task 6's smoke runs the live call once per account but resolves the account from the pointer, so it exercises tier 2 only; tier 1 is covered offline in Task 2. A live tier-1 test would need a throwaway lane directory, which belongs with sub-project 2's `lane.sh`.
