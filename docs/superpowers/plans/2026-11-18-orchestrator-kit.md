# Orchestrator Kit Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A hub-and-spoke orchestrator where a strong model dispatches cheap builders into isolated lane worktrees, and sees one status line per lane instead of their work product.

**Architecture:** Three artifacts with one writer each — the hub writes a brief, each builder writes its own one-line status file and its own report file, and the hub collates a board from the status files. `pi-actors` carries control; disk carries data. Account selection is a property of the lane (sub-project 1's shim resolves it), never of the spawn call.

**Tech Stack:** POSIX-ish bash, `python3` for JSON (never `jq`), `pi` + `pi-actors` + `pi-verified-goal`, git worktrees. No package manager, no build step.

**Spec:** [`docs/specs/2026-11-18-orchestrator-kit-design.md`](../../specs/2026-11-18-orchestrator-kit-design.md) (approved 2026-11-18)

## Global Constraints

- **One writer per file, always.** Lanes never share a writable path. The hub collates; it never asks a builder to append to a shared board.
- **A builder's pushed answer to the hub is its status line and nothing else.** `pi-actors` cuts a child's answer at 16K characters, so verbosity is contained by contract, not by truncation.
- **Verdict vocabulary, exactly:** `GREEN` | `RED` | `PARKED-LIMIT` | `LOST`.
- **Counts carry a denominator**: `^[0-9]+ of [0-9]+$`. A verdict is counts with a denominator **over assertions whose red state has been observed**.
- **Absence is reported, never interpreted.** A missing status file is a `MISSING` row, never a green one and never an inferred failure.
- **The auditor's model ≠ the builder's model.** Enforced by the dispatcher, not requested in a prompt.
- **Lanes never run the global gate.** The hub does. (pdfleap 2026-10-09: six lanes running `gates` drove the test row 115 s → 662 s at load average 72.89 and the 600 s watchdog killed five of six agents.)
- **Formatting is not in verify.** It runs once at the hub before merge.
- **`fast: true` is never passed to a `claude-sdk` builder** — unsupported for that provider.
- **The hub never uses `pi -p`** — the parent's exit says nothing about the tree (measured: root disconnected at 13:43:50.498, child reported at 13:43:53.467).
- `maxSpawns` starts at **3**, derived from claude-sdk's `maxSessions` default of 3 per pi process. Raising it requires a measured run.
- `${VAR-}` is house style. A lint over `lib/*.sh` and `bin/*` fails on any unguarded `$HOME` or `${HOME}`.
- Counts with a denominator in every suite; a skip counts against the denominator and is never a pass; the exit code is not the verdict.

## File Structure

| File | Responsibility |
|---|---|
| `lib/status.sh` | The status-line contract: write, parse, validate. The hub's only view of a lane. |
| `lib/brief.sh` | The brief contract: write, validate, read one field. |
| `lib/limits.sh` | Usage-limit matching, owned here because the upstream regex misses the error that matters. |
| `lib/dispatch.sh` | Tier → model, auditor ≠ builder, spawn-argument assembly. Pure; no spawning. |
| `bin/lane` | `new` / `list` / `rm` / `pin`. Portable worktree + `.lane-env` + optional repo hook. |
| `bin/board` | Collates `lanes/*.status` into the hub's board. Owns MISSING / MALFORMED / MISMATCH. |
| `bin/dispatch` | CLI over `lib/dispatch.sh`: validates a brief, prints the spawn call the hub makes. |
| `policy/BRIEF-TEMPLATE.md` | The brief's required fields, ported from the owner's lane-rules. |
| `test/unit/status.test.sh` … `dispatch.test.sh` | One suite per unit, offline. |

`lib/` holds pure functions; `bin/` holds the CLIs. Same split sub-project 1 established, and the reason is unchanged: three consumers of one fact must not each spell it themselves.

Existing conventions these tasks must follow (read before writing any test):
- `assert_eq <actual> <expected> <label>` — **actual first**.
- Every test sources `test/lib/assert.sh` and `test/lib/env.sh` (the latter pins `python3`, which is an asdf shim that otherwise resolves by walking up from cwd).
- `test/lib/homelint.sh` and `test/lib/timeout.sh` exist; reuse, never copy.
- Fixtures redirect `HOME` and `PI_HARNESS_TEST_AGENT_DIR` to `mktemp -d` trees, and reach lane trees **through a symlink the test creates** so logical-vs-physical path handling is exercised structurally rather than by `mktemp`'s accident.

---

### Task 1: `lib/status.sh` — the status-line contract

**Files:**
- Create: `lib/status.sh`
- Test: `test/unit/status.test.sh`

**Interfaces:**
- Consumes: nothing.
- Produces: `status_dir` → prints the lanes directory (`${PI_HARNESS_LANES_DIR:-$PWD/lanes}`). `status_write <lane> <verdict> <counts> <report> <model> <account>` → writes `<status_dir>/<lane>.status` atomically; returns 2 on an invalid verdict or counts. `status_parse <file>` → prints six TAB-separated fields; returns 1 if absent, 2 if malformed. `status_valid_counts <text>` → 0 if it matches `^[0-9]+ of [0-9]+$`. `status_valid_verdict <text>` → 0 if one of the four.

- [ ] **Step 1: Write the failing test**

Create `test/unit/status.test.sh`:

```bash
#!/usr/bin/env bash
# Hermetic: everything lives under a mktemp fixture; no real lane is touched.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"

FIX="$(mktemp -d)"; trap 'rm -rf "$FIX"' EXIT
export PI_HARNESS_LANES_DIR="$FIX/lanes"; mkdir -p "$PI_HARNESS_LANES_DIR"
. "$ROOT/lib/status.sh"

# --- the vocabulary is closed ---
status_valid_verdict GREEN;        assert_status 0 $? "GREEN is a verdict"
status_valid_verdict PARKED-LIMIT; assert_status 0 $? "PARKED-LIMIT is a verdict"
status_valid_verdict ok;           assert_status 1 $? "lowercase 'ok' is not a verdict"
status_valid_verdict PASSED;       assert_status 1 $? "PASSED is not in the vocabulary"

# --- counts must carry a denominator ---
status_valid_counts "43 of 43"; assert_status 0 $? "counts with a denominator are valid"
status_valid_counts "43";       assert_status 1 $? "a bare count is refused (no denominator)"
status_valid_counts "all";      assert_status 1 $? "a word is not counts"
status_valid_counts "exit 0";   assert_status 1 $? "an exit code is not a verdict"

# --- write then parse round-trips all six fields ---
status_write auth GREEN "43 of 43" docs/lanes/x-auth-report.md sonnet-5-5 work
assert_status 0 $? "status_write accepts a well-formed line"
assert_eq "$(status_parse "$PI_HARNESS_LANES_DIR/auth.status" | tr '\t' '|')" \
  "auth|GREEN|43 of 43|docs/lanes/x-auth-report.md|sonnet-5-5|work" \
  "write/parse round-trips all six fields"

# --- bad input is refused at the WRITE boundary, not discovered at read time ---
status_write bad GREEN "43" r.md m a
assert_status 2 $? "write refuses counts with no denominator"
assert_eq "$([ -e "$PI_HARNESS_LANES_DIR/bad.status" ] && echo yes || echo no)" "no" \
  "a refused write leaves no file behind"

# --- absence and corruption are DIFFERENT, and neither is success ---
status_parse "$PI_HARNESS_LANES_DIR/nosuch.status" >/dev/null 2>&1
assert_status 1 $? "an absent status file returns 1 (absent), not 0"
printf 'auth\tGREEN\n' > "$PI_HARNESS_LANES_DIR/torn.status"
status_parse "$PI_HARNESS_LANES_DIR/torn.status" >/dev/null 2>&1
assert_status 2 $? "a truncated line returns 2 (malformed), distinct from absent"

# --- one writer per file: a second write replaces, never appends ---
status_write auth RED "7 of 13" docs/lanes/x-auth-report.md haiku-5-5 personal
assert_eq "$(wc -l < "$PI_HARNESS_LANES_DIR/auth.status" | tr -d ' ')" "1" \
  "re-writing a status replaces the line rather than appending"

assert_summary
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `bash test/unit/status.test.sh`
Expected: FAIL — `lib/status.sh: No such file or directory`

- [ ] **Step 3: Write the minimal implementation**

Create `lib/status.sh`:

```bash
#!/usr/bin/env bash
# The status line is the hub's ENTIRE view of a lane. pi-actors delivers a
# child's full answer to its parent cut at 16K characters, so a verbose
# builder would otherwise cost the hub 16K per lane; this contract makes it
# cost one row. Validation happens at the WRITE boundary so a malformed line
# never reaches the board.
STATUS_VERDICTS='GREEN RED PARKED-LIMIT LOST'
STATUS_COUNTS_RE='^[0-9]+ of [0-9]+$'

status_dir() { printf '%s\n' "${PI_HARNESS_LANES_DIR:-${PWD}/lanes}"; }

status_valid_verdict() { # <text>
  local v w
  for w in $STATUS_VERDICTS; do [ "${1-}" = "$w" ] && return 0; done
  return 1
}

status_valid_counts() { [[ "${1-}" =~ $STATUS_COUNTS_RE ]]; }

status_write() { # <lane> <verdict> <counts> <report> <model> <account>
  local lane="${1-}" verdict="${2-}" counts="${3-}" report="${4-}" model="${5-}" acct="${6-}"
  [ -n "$lane" ] || return 2
  status_valid_verdict "$verdict" || return 2
  status_valid_counts "$counts" || return 2
  [ -n "$report" ] && [ -n "$model" ] && [ -n "$acct" ] || return 2
  local dir; dir="$(status_dir)"; mkdir -p "$dir" || return 2
  local tmp="$dir/.$lane.status.$$"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$lane" "$verdict" "$counts" "$report" "$model" "$acct" > "$tmp" \
    && mv -f "$tmp" "$dir/$lane.status"
}

status_parse() { # <file> -> six TAB fields | 1 absent | 2 malformed
  local f="${1-}"
  [ -f "$f" ] || return 1
  local line; line="$(head -1 "$f")"
  local n; n="$(awk -F'\t' '{print NF}' <<<"$line")"
  [ "${n:-0}" -eq 6 ] || return 2
  local verdict counts
  verdict="$(cut -f2 <<<"$line")"; counts="$(cut -f3 <<<"$line")"
  status_valid_verdict "$verdict" || return 2
  status_valid_counts "$counts" || return 2
  printf '%s\n' "$line"
}
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `bash test/unit/status.test.sh`
Expected: all green. **Record the actual count in your report.** The number stated when this plan was written was an estimate, not a computation — if yours differs, the test is right and the plan was wrong. Do NOT adjust a test to match a number.

- [ ] **Step 5: Prove each assertion can fail**

This plan's predecessor shipped ten assertions that were green and measured nothing. For each of these three, copy `lib/status.sh` to `./.scratch-s/lib/status.sh`, apply the change, point the test at the copy, and record the RED output:

1. Add `PASSED` to `STATUS_VERDICTS` → "PASSED is not in the vocabulary" must go RED.
2. Change `STATUS_COUNTS_RE` to `^[0-9]+` → "a bare count is refused" must go RED.
3. Make `status_parse` return 1 instead of 2 for a 2-field line → "a truncated line returns 2 (malformed), distinct from absent" must go RED.

- [ ] **Step 6: Commit**

```bash
git add lib/status.sh test/unit/status.test.sh
git commit -m "Add the status-line contract: the hub's only view of a lane

Validation at the write boundary, so a malformed line never reaches the
board. Absence (1) and corruption (2) are distinct return codes: a
missing status is reported as missing, never interpreted as either
success or failure.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 2: `lib/brief.sh` and the brief template

**Files:**
- Create: `lib/brief.sh`, `policy/BRIEF-TEMPLATE.md`
- Test: `test/unit/brief.test.sh`

**Interfaces:**
- Consumes: nothing.
- Produces: `brief_required_fields` → prints the required field names, one per line. `brief_field <file> <name>` → prints that field's value; returns 1 if absent. `brief_validate <file>` → returns 0 if every required field is present and non-empty, 2 otherwise, printing the first missing field name to stderr. `brief_tier <file>` → prints `mechanical`|`feature`|`tracer`; returns 2 on anything else.

- [ ] **Step 1: Write the failing test**

Create `test/unit/brief.test.sh`:

```bash
#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
FIX="$(mktemp -d)"; trap 'rm -rf "$FIX"' EXIT
. "$ROOT/lib/brief.sh"

good="$FIX/auth.brief.md"
cat > "$good" <<'EOF'
# Lane: auth

- Objective: Replace the session cookie parser with the typed reader.
- Tier: feature
- Files in scope: src/auth/cookie.ts, src/auth/session.ts
- Verify: bun lint:types && bunx vitest run tests/auth/cookie.test.ts
- Report: docs/lanes/2026-11-18-auth-report.md
- Account: work
- Done means: the Verify command's counts with denominators, plus auditor approval.
- Do not run: bun run gates (the hub runs it)
EOF

assert_eq "$(brief_field "$good" Tier)" "feature" "reads a field by name"
assert_eq "$(brief_field "$good" 'Files in scope')" \
  "src/auth/cookie.ts, src/auth/session.ts" "reads a multi-word field name"
brief_field "$good" Nonesuch >/dev/null 2>&1
assert_status 1 $? "an absent field returns 1"
brief_validate "$good"; assert_status 0 $? "a complete brief validates"
assert_eq "$(brief_tier "$good")" "feature" "brief_tier reads the tier"

# every required field is actually required -- drop each in turn
for f in Objective Tier 'Files in scope' Verify Report Account 'Done means' 'Do not run'; do
  grep -v "^- $f:" "$good" > "$FIX/missing.md"
  brief_validate "$FIX/missing.md" >/dev/null 2>&1
  assert_status 2 $? "validate refuses a brief missing: $f"
done

# a present-but-empty field is as bad as an absent one
sed 's|^- Verify:.*|- Verify:|' "$good" > "$FIX/empty.md"
brief_validate "$FIX/empty.md" >/dev/null 2>&1
assert_status 2 $? "validate refuses an empty required field"

# the tier vocabulary is closed -- a typo must not silently pick a model later
sed 's|^- Tier: feature|- Tier: medium|' "$good" > "$FIX/badtier.md"
brief_tier "$FIX/badtier.md" >/dev/null 2>&1
assert_status 2 $? "an unknown tier is refused, not defaulted"

# the shipped template must itself satisfy the validator
brief_validate "$ROOT/policy/BRIEF-TEMPLATE.md" >/dev/null 2>&1
assert_status 0 $? "the shipped BRIEF-TEMPLATE.md validates against its own rules"

assert_summary
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `bash test/unit/brief.test.sh`
Expected: FAIL — `lib/brief.sh: No such file or directory`

- [ ] **Step 3: Write the implementation and the template**

Create `lib/brief.sh`:

```bash
#!/usr/bin/env bash
# The brief is the hub's instruction to one builder. Fields are ported from
# the owner's docs/lanes/2026-10-10-lane-rules.md, which already encodes the
# expensive lessons -- notably "Files in scope" (bounds the lane, makes its
# diff reviewable) and "Do not run" (lanes never run the global gate).
BRIEF_TIERS='mechanical feature tracer'

brief_required_fields() {
  printf '%s\n' Objective Tier 'Files in scope' Verify Report Account 'Done means' 'Do not run'
}

brief_field() { # <file> <name> -> value | 1 absent-or-empty
  local f="${1-}" name="${2-}" v
  [ -f "$f" ] || return 1
  v="$(sed -nE "s/^- ${name}:[[:space:]]*(.*)$/\1/p" "$f" | head -1)"
  [ -n "$v" ] || return 1
  printf '%s\n' "$v"
}

brief_validate() { # <file> -> 0 | 2, naming the first missing field on stderr
  local f="${1-}" name
  [ -f "$f" ] || { printf 'brief_validate: no such file: %s\n' "$f" >&2; return 2; }
  while IFS= read -r name; do
    brief_field "$f" "$name" >/dev/null || {
      printf 'brief_validate: missing or empty field: %s\n' "$name" >&2; return 2; }
  done < <(brief_required_fields)
  return 0
}

brief_tier() { # <file> -> tier | 2
  local t w; t="$(brief_field "${1-}" Tier)" || return 2
  for w in $BRIEF_TIERS; do [ "$t" = "$w" ] && { printf '%s\n' "$t"; return 0; }; done
  printf 'brief_tier: unknown tier %q (expected one of: %s)\n' "$t" "$BRIEF_TIERS" >&2
  return 2
}
```

Create `policy/BRIEF-TEMPLATE.md`:

```markdown
# Lane: <lane-name>

- Objective: <one sentence. What this lane must make true.>
- Tier: mechanical
- Files in scope: <explicit paths. This bounds the lane and makes its diff reviewable.>
- Verify: <exact runnable command. Typecheck plus the tests you touched. Fast.>
- Report: docs/lanes/<date>-<lane>-report.md
- Account: <work|personal. Recorded for the trail; the lane's .lane-env decides.>
- Done means: the Verify command's counts with denominators, plus auditor approval.
- Do not run: the global gate (the hub runs it)

## Report shape

Write the narrative to the Report path above, in this order:

1. **Seam surprises first** — what the code was actually like, versus what the brief assumed.
2. **What you measured**, with numbers.
3. **What you changed.**
4. **Verdicts verbatim**, with denominators. Never an exit code, never a notification.
5. **What you left undone**, and why.

## Your answer to the hub

One line, and nothing else — your status line. The narrative goes in the
report file. The hub reads rows, not reports.
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `bash test/unit/brief.test.sh`
Expected: all green. **Record the actual count in your report.** The number stated when this plan was written was an estimate, not a computation — if yours differs, the test is right and the plan was wrong. Do NOT adjust a test to match a number.

- [ ] **Step 5: Prove each assertion can fail**

On a scratch copy under `./.scratch-b/`:
1. Make `brief_field` return 0 for an empty value → "validate refuses an empty required field" must go RED.
2. Drop `'Do not run'` from `brief_required_fields` → "validate refuses a brief missing: Do not run" must go RED.
3. Make `brief_tier` echo any value it reads → "an unknown tier is refused, not defaulted" must go RED.

Record all three RED outputs.

- [ ] **Step 6: Commit**

```bash
git add lib/brief.sh policy/BRIEF-TEMPLATE.md test/unit/brief.test.sh
git commit -m "Add the brief contract, ported from the owner's lane rules

Fields come from docs/lanes/2026-10-10-lane-rules.md rather than
invention: 'Files in scope' bounds the lane, and 'Do not run' carries
the rule that lanes never run the global gate -- six lanes that did
drove the test row 115s to 662s and the watchdog killed five of six.

The shipped template is asserted against its own validator, so the
example cannot drift from the rules it demonstrates.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 3: `lib/limits.sh` — the usage-limit matcher this kit has to own

**Files:**
- Create: `lib/limits.sh`
- Test: `test/unit/limits.test.sh`

**Interfaces:**
- Consumes: nothing.
- Produces: `limit_match <text>` → returns 0 when the text is usage-limit-shaped, 1 otherwise. `limit_should_park <text> <consecutive-generic-errors>` → returns 0 when the lane should park: either `limit_match` succeeds, or the count of consecutive generic provider errors is ≥ 2.

**Why this exists:** `pi-verified-goal` already classifies errors (`src/state.ts:228`) with
`/usage limit|quota|rate limit|insufficient[_ ]credit|billing|429/i`. That regex does **not**
match the one subscription-limit error documented by name — `400 Third-party apps now draw
from your extra usage` has no `429`, no `quota`, no `rate limit`, and "extra usage" is not
"usage limit". The recorded condition for adopting the upstream signal required a
*structured* channel; it is a regex, so the condition did not ripen.

- [ ] **Step 1: Write the failing test**

Create `test/unit/limits.test.sh`:

```bash
#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/lib/limits.sh"

# THE case upstream misses. If only one assertion in this file survives, this one.
limit_match '400 Third-party apps now draw from your extra usage'
assert_status 0 $? "matches the documented subscription-limit error"

for t in '429 Too Many Requests' \
         'rate limit exceeded, retry after 60s' \
         'You have exceeded your usage limit for this period' \
         'quota exhausted'; do
  limit_match "$t"; assert_status 0 $? "matches: ${t:0:40}"
done

# must NOT match -- a matcher that fires on everything parks every lane
for t in 'ENOENT: no such file or directory' \
         'TypeError: cannot read property of undefined' \
         'the user asked about usage of this function' \
         'connection reset by peer'; do
  limit_match "$t"; assert_status 1 $? "does not match: ${t:0:40}"
done

# the backstop: two consecutive generic errors park a lane even unmatched
limit_should_park 'connection reset by peer' 0; assert_status 1 $? "one generic error does not park"
limit_should_park 'connection reset by peer' 1; assert_status 1 $? "a second is the 2nd -- still 1 prior"
limit_should_park 'connection reset by peer' 2; assert_status 0 $? "two prior generic errors park the lane"
limit_should_park '429 Too Many Requests' 0;    assert_status 0 $? "a matched limit parks immediately"

assert_summary
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `bash test/unit/limits.test.sh`
Expected: FAIL — `lib/limits.sh: No such file or directory`

- [ ] **Step 3: Write the minimal implementation**

Create `lib/limits.sh`:

```bash
#!/usr/bin/env bash
# Owned here, not inherited. pi-verified-goal's classifier (state.ts:228) uses
#   /usage limit|quota|rate limit|insufficient[_ ]credit|billing|429/i
# which does NOT match '400 Third-party apps now draw from your extra usage' --
# the one subscription-limit error the extension documents by name. "extra
# usage" is not "usage limit", and there is no 429 or quota in it.
#
# 'draw from your extra usage' is listed explicitly rather than loosening the
# pattern to bare 'usage': prose about a function's usage must not park a lane.
LIMIT_RE='(429|too many requests|quota|rate[ _-]?limit|usage limit|insufficient[ _]credit|draw from your extra usage)'
LIMIT_PARK_AFTER=2

limit_match() { # <text> -> 0 limit-shaped | 1 not
  printf '%s' "${1-}" | grep -qiE "$LIMIT_RE"
}

limit_should_park() { # <text> <consecutive-generic-errors> -> 0 park | 1 continue
  limit_match "${1-}" && return 0
  [ "${2:-0}" -ge "$LIMIT_PARK_AFTER" ]
}
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `bash test/unit/limits.test.sh`
Expected: all green. **Record the actual count in your report.** The number stated when this plan was written was an estimate, not a computation — if yours differs, the test is right and the plan was wrong. Do NOT adjust a test to match a number.

- [ ] **Step 5: Prove the load-bearing assertions can fail**

On a scratch copy under `./.scratch-l/`:
1. Remove `draw from your extra usage` from `LIMIT_RE` → "matches the documented subscription-limit error" must go RED. **This is the assertion the whole file exists for; show its red state.**
2. Loosen `usage limit` to bare `usage` → "does not match: the user asked about usage of this function" must go RED.
3. Set `LIMIT_PARK_AFTER=1` → "one generic error does not park" must go RED.

- [ ] **Step 6: Commit**

```bash
git add lib/limits.sh test/unit/limits.test.sh
git commit -m "Own the usage-limit matcher instead of inheriting one

pi-verified-goal's classifier does not match the one subscription-limit
error the extension documents by name: '400 Third-party apps now draw
from your extra usage' contains no 429, no quota, and 'extra usage' is
not 'usage limit'. The recorded condition for adopting it required a
structured signal; it is a regex, so the condition did not ripen.

'draw from your extra usage' is listed explicitly rather than loosening
the pattern to bare 'usage', so prose about a function's usage cannot
park a lane. A two-consecutive-generic-errors backstop covers limits
phrased in a way no matcher anticipated.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 4: `bin/lane` — portable lane creation

**Files:**
- Create: `bin/lane`
- Test: `test/unit/lane.test.sh`

**Interfaces:**
- Consumes: `acct_dir` from `lib/accounts.sh` (validates an account name before pinning).
- Produces: `bin/lane new <name> [base]` → creates a worktree at `<parent>/<repo>-<name>`, writes `.lane-env`, adds it to `info/exclude`, runs `.pi/lane-setup.sh` if the repo has one. `bin/lane list` → one line per lane: name, path, branch, account. `bin/lane rm <name>` → refuses a dirty lane (exit 1). `bin/lane pin <name> <account>` → rewrites that lane's `LANE_ACCOUNT`.

**Design notes the implementer needs:**
- Lanes are **siblings** of the repo (`$(dirname "$ROOT")/$(basename "$ROOT")-<name>`), matching pdfleap's layout. The baseline's pin walk goes *up* from `$PWD` and stops before `$HOME`, so a sibling lane's own `.lane-env` is what it finds — a repo-root pin would reach nothing.
- `.lane-env` must be written in the form the baseline's `lane_pin_parse` accepts: `export LANE_ACCOUNT=<name>`. The two halves must agree on the grammar, and Task 4's test asserts that directly.
- **Base defaults to `HEAD`, not `main`** — pdfleap learned this the expensive way: five lanes silently based on `main` landed five merged PRs behind, producing conflicts that read like deliberate reverts.
- The repo hook is `.pi/lane-setup.sh`, run with cwd = the new lane, and **its failure must not leave a half-made lane silently**: report it and exit non-zero with the lane still on disk for inspection.

- [ ] **Step 1: Write the failing test**

Create `test/unit/lane.test.sh`:

```bash
#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
. "$ROOT/lib/accounts.sh"
. "$ROOT/lib/resolve.sh"   # to assert the two halves agree on the grammar

FIX="$(mktemp -d)"; trap 'rm -rf "$FIX"' EXIT
export HOME="$FIX/home"; mkdir -p "$HOME/.claude-work"
# a throwaway git repo to make lanes in
REPO="$FIX/proj"; mkdir -p "$REPO"
git -C "$REPO" init -q; git -C "$REPO" config user.email t@t; git -C "$REPO" config user.name t
echo one > "$REPO/f.txt"; git -C "$REPO" add f.txt; git -C "$REPO" commit -qm one

( cd "$REPO" && bash "$ROOT/bin/lane" new alpha work >/dev/null 2>&1 )
assert_status 0 $? "lane new exits 0"
LANE="$FIX/proj-alpha"
assert_eq "$([ -d "$LANE" ] && echo yes || echo no)" "yes" "the lane is a SIBLING of the repo"
assert_eq "$([ -f "$LANE/.lane-env" ] && echo yes || echo no)" "yes" ".lane-env is written"

# the grammar must be the one the baseline parser accepts -- not a lookalike
assert_eq "$(lane_pin_parse "$LANE/.lane-env")" "work" \
  "the baseline's lane_pin_parse reads the pin bin/lane wrote"

# base defaults to HEAD, not main
git -C "$REPO" checkout -q -b main 2>/dev/null || true
echo two >> "$REPO/f.txt"; git -C "$REPO" commit -qam two
( cd "$REPO" && bash "$ROOT/bin/lane" new beta work >/dev/null 2>&1 )
assert_eq "$(git -C "$FIX/proj-beta" log --oneline | wc -l | tr -d ' ')" "2" \
  "a new lane is based on HEAD, not on an older main"

# the repo hook runs, with cwd = the lane
mkdir -p "$REPO/.pi"
printf '#!/usr/bin/env bash\npwd > ./hook-ran.txt\n' > "$REPO/.pi/lane-setup.sh"
chmod +x "$REPO/.pi/lane-setup.sh"
( cd "$REPO" && bash "$ROOT/bin/lane" new gamma work >/dev/null 2>&1 )
assert_eq "$([ -f "$FIX/proj-gamma/hook-ran.txt" ] && echo yes || echo no)" "yes" \
  "the repo's .pi/lane-setup.sh hook runs"
assert_eq "$(cd "$FIX/proj-gamma" && pwd -P)" "$(cat "$FIX/proj-gamma/hook-ran.txt")" \
  "the hook runs with cwd = the new lane"

# a failing hook must not report success
printf '#!/usr/bin/env bash\nexit 3\n' > "$REPO/.pi/lane-setup.sh"
( cd "$REPO" && bash "$ROOT/bin/lane" new delta work >/dev/null 2>&1 )
assert_status 1 $? "a failing hook makes lane new exit non-zero"
assert_eq "$([ -d "$FIX/proj-delta" ] && echo yes || echo no)" "yes" \
  "the half-made lane is left on disk for inspection, not silently removed"
rm -f "$REPO/.pi/lane-setup.sh"

# an invalid or logged-out account is refused BEFORE a worktree is made
( cd "$REPO" && bash "$ROOT/bin/lane" new eps ../etc >/dev/null 2>&1 )
assert_status 1 $? "an invalid account name is refused"
assert_eq "$([ -d "$FIX/proj-eps" ] && echo yes || echo no)" "no" \
  "a refused account creates no worktree"

# rm refuses a dirty lane
echo dirty > "$LANE/scratch.txt"
( cd "$REPO" && bash "$ROOT/bin/lane" rm alpha >/dev/null 2>&1 )
assert_status 1 $? "rm refuses a dirty lane"
assert_eq "$([ -d "$LANE" ] && echo yes || echo no)" "yes" "a refused rm leaves the lane alone"

# pin rewrites the account without touching the rest of .lane-env
( cd "$REPO" && bash "$ROOT/bin/lane" pin beta personal >/dev/null 2>&1 ) || true
mkdir -p "$HOME/.claude-personal"
( cd "$REPO" && bash "$ROOT/bin/lane" pin beta personal >/dev/null 2>&1 )
assert_eq "$(lane_pin_parse "$FIX/proj-beta/.lane-env")" "personal" "pin rewrites LANE_ACCOUNT"
assert_eq "$(grep -c '^export LANE=' "$FIX/proj-beta/.lane-env")" "1" \
  "pin leaves the other .lane-env lines intact"

assert_summary
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `bash test/unit/lane.test.sh`
Expected: FAIL — `bin/lane: No such file or directory`

- [ ] **Step 3: Write the implementation**

Create `bin/lane` (make it executable). Keep it under ~110 lines; the per-repo build
work belongs in the hook, not here:

```bash
#!/usr/bin/env bash
# A lane is a git worktree with its own .lane-env naming an account. Everything
# repo-specific (installs, ports, browsers) belongs in the repo's own
# .pi/lane-setup.sh hook -- this file stays portable.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/../lib/accounts.sh"

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "lane: not in a git repo" >&2; exit 1; }
PARENT="$(dirname "$ROOT")"; REPO="$(basename "$ROOT")"
lane_dir() { printf '%s/%s-%s\n' "$PARENT" "$REPO" "${1-}"; }

cmd_new() { # <name> <account> [base]
  local name="${1-}" acct="${2-}" base="${3-HEAD}" dir
  [ -n "$name" ] && [ -n "$acct" ] || { echo "usage: lane new <name> <account> [base]" >&2; exit 1; }
  # Refuse the account BEFORE making a worktree, so a typo leaves nothing behind.
  acct_dir "$acct" >/dev/null 2>&1 || { printf 'lane: invalid account name %q\n' "$acct" >&2; exit 1; }
  [ -d "$(acct_dir "$acct")" ] || { printf 'lane: no such account directory: %s\n' "$(acct_dir "$acct")" >&2; exit 1; }
  dir="$(lane_dir "$name")"
  [ -e "$dir" ] && { echo "lane: already exists: $dir" >&2; exit 1; }
  # Base on HEAD, not main: pdfleap put five lanes five merged PRs behind by
  # defaulting to main, producing conflicts that read as deliberate reverts.
  git worktree add -b "lane/$name" "$dir" "$base" >/dev/null || exit 1
  local excl; excl="$(git -C "$dir" rev-parse --git-path info/exclude)"
  mkdir -p "$(dirname "$excl")"
  grep -qxF '.lane-env' "$excl" 2>/dev/null || echo '.lane-env' >> "$excl"
  # The grammar here must be exactly what lib/resolve.sh's lane_pin_parse accepts.
  cat > "$dir/.lane-env" <<ENV
# Source before working in this lane:  . ./.lane-env
export LANE=$name
export LANE_ACCOUNT=$acct
ENV
  if [ -x "$ROOT/.pi/lane-setup.sh" ]; then
    ( cd "$dir" && "$ROOT/.pi/lane-setup.sh" ) || {
      printf 'lane: .pi/lane-setup.sh failed; lane left at %s for inspection\n' "$dir" >&2
      exit 1; }
  fi
  printf 'lane %s ready\n  dir     %s\n  branch  lane/%s\n  account %s\n' "$name" "$dir" "$name" "$acct"
}

cmd_list() {
  local d name
  for d in "$PARENT/$REPO"-*; do
    [ -d "$d/.git" ] || [ -f "$d/.git" ] || continue
    name="${d##*/"$REPO"-}"
    printf '%-14s %-50s %-16s %s\n' "$name" "$d" \
      "$(git -C "$d" branch --show-current 2>/dev/null)" \
      "$(sed -nE 's/^export LANE_ACCOUNT=(.*)$/\1/p' "$d/.lane-env" 2>/dev/null | head -1)"
  done
}

cmd_rm() { # <name>
  local name="${1-}" dir; dir="$(lane_dir "$name")"
  [ -d "$dir" ] || { echo "lane: no such lane: $name" >&2; exit 1; }
  # .lane-env is in info/exclude, so it does not count as dirt.
  if [ -n "$(git -C "$dir" status --porcelain 2>/dev/null)" ]; then
    echo "lane: $name is dirty; refusing to remove" >&2
    git -C "$dir" status --short >&2
    exit 1
  fi
  git worktree remove "$dir" && echo "removed lane $name"
}

cmd_pin() { # <name> <account>
  local name="${1-}" acct="${2-}" dir; dir="$(lane_dir "$name")"
  [ -f "$dir/.lane-env" ] || { echo "lane: no such lane: $name" >&2; exit 1; }
  acct_dir "$acct" >/dev/null 2>&1 && [ -d "$(acct_dir "$acct")" ] \
    || { printf 'lane: invalid or missing account %q\n' "$acct" >&2; exit 1; }
  local tmp="$dir/.lane-env.tmp$$"
  sed -E "s|^export LANE_ACCOUNT=.*$|export LANE_ACCOUNT=$acct|" "$dir/.lane-env" > "$tmp" \
    && mv -f "$tmp" "$dir/.lane-env"
  printf 'lane %s pinned to %s\n' "$name" "$acct"
}

case "${1-}" in
  new)  shift; cmd_new "$@" ;;
  list) cmd_list ;;
  rm)   shift; cmd_rm "$@" ;;
  pin)  shift; cmd_pin "$@" ;;
  *) echo "usage: lane {new <name> <account> [base]|list|rm <name>|pin <name> <account>}" >&2; exit 2 ;;
esac
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `bash test/unit/lane.test.sh`
Expected: all green. **Record the actual count in your report.** The number stated when this plan was written was an estimate, not a computation — if yours differs, the test is right and the plan was wrong. Do NOT adjust a test to match a number.

- [ ] **Step 5: Prove the load-bearing assertions can fail**

On a scratch copy under `./.scratch-ln/`:
1. Change the `.lane-env` heredoc to write `LANE_ACCOUNT=$acct` **without** the `export` prefix → "the baseline's lane_pin_parse reads the pin bin/lane wrote" should still pass (the parser accepts both). Then change it to `ACCOUNT=$acct` → that assertion must go RED. This is the one that keeps the two halves agreeing.
2. Default `base` to `main` instead of `HEAD` → "a new lane is based on HEAD, not on an older main" must go RED.
3. Move the account check *after* `git worktree add` → "a refused account creates no worktree" must go RED.
4. Make the hook's failure non-fatal → "a failing hook makes lane new exit non-zero" must go RED.

- [ ] **Step 6: Commit**

```bash
chmod +x bin/lane
git add bin/lane test/unit/lane.test.sh
git commit -m "Add portable lane creation: worktree, pin, optional repo hook

Everything repo-specific stays in the repo's own .pi/lane-setup.sh, so
the kit works on a repo that has none. Lanes are siblings of the repo,
matching the baseline's pin walk, which goes up from \$PWD and stops
before \$HOME -- a repo-root pin would reach nothing from a sibling.

Base defaults to HEAD, not main: pdfleap put five lanes five merged PRs
behind by defaulting to main, producing conflicts that read as
deliberate reverts.

The test asserts the baseline's own lane_pin_parse reads what bin/lane
writes, so the two halves cannot drift on the grammar.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 5: `bin/board` — the collator

**Files:**
- Create: `bin/board`
- Test: `test/unit/board.test.sh`

**Interfaces:**
- Consumes: `status_parse`, `status_dir` from `lib/status.sh`.
- Produces: `bin/board [--expect <lane>,...]` → prints one row per lane, newest-first by mtime, plus a trailing summary line `N lanes: G green, R red, P parked, L lost, M missing, X malformed`. Exit 0 always — the board is a report, not a gate. Rows use these shapes, and only these:
  - a valid status → its six fields
  - `MISSING <lane>` for a lane named in `--expect` with no status file
  - `MALFORMED <lane> <file>` for a status file `status_parse` rejects
  - `MISMATCH <lane> <report-path>` for a valid status whose named report file does not exist

**Why MISMATCH exists:** a builder that dies after writing `GREEN` but before its report
leaves a green row and no narrative. Cross-checking the named path turns that into a
visible mismatch rather than a trusted green.

- [ ] **Step 1: Write the failing test**

Create `test/unit/board.test.sh`:

```bash
#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
FIX="$(mktemp -d)"; trap 'rm -rf "$FIX"' EXIT
export PI_HARNESS_LANES_DIR="$FIX/lanes"; mkdir -p "$PI_HARNESS_LANES_DIR" "$FIX/docs/lanes"
. "$ROOT/lib/status.sh"
cd "$FIX"   # report paths in a status line are relative to the hub's cwd

: > "$FIX/docs/lanes/auth.md"
status_write auth GREEN "43 of 43" docs/lanes/auth.md sonnet-5-5 work
: > "$FIX/docs/lanes/parse.md"
status_write parse RED "7 of 13" docs/lanes/parse.md haiku-5-5 personal
status_write ghost GREEN "9 of 9" docs/lanes/absent.md haiku-5-5 work   # report missing
printf 'torn\tGREEN\n' > "$PI_HARNESS_LANES_DIR/torn.status"

OUT="$(bash "$ROOT/bin/board" --expect auth,parse,ghost,torn,neverran 2>&1)"

assert_eq "$(grep -c '^auth[[:space:]].*GREEN' <<<"$OUT")" "1" "a valid green lane shows its row"
assert_eq "$(grep -c '^parse[[:space:]].*RED' <<<"$OUT")"  "1" "a red lane shows its row"
assert_eq "$(grep -c '^MISSING neverran' <<<"$OUT")" "1" \
  "a lane with no status file is MISSING, not green"
assert_eq "$(grep -c '^MALFORMED torn' <<<"$OUT")" "1" \
  "a torn status file is MALFORMED, distinct from missing"
assert_eq "$(grep -c '^MISMATCH ghost' <<<"$OUT")" "1" \
  "a green status naming a report that does not exist is MISMATCH, not trusted"
assert_eq "$(grep -c 'GREEN' <<<"$OUT")" "1" \
  "the mismatched lane does NOT also appear as green"
assert_eq "$(grep -cE '^5 lanes: 1 green, 1 red, 0 parked, 0 lost, 1 missing, 1 malformed' <<<"$OUT")" "1" \
  "the summary line counts every category"

# the board is a report, not a gate
bash "$ROOT/bin/board" --expect neverran >/dev/null 2>&1
assert_status 0 $? "the board exits 0 even with missing lanes"

# a parked lane is reported as parked, with its account visible
status_write slow PARKED-LIMIT "0 of 0" docs/lanes/auth.md sonnet-5-5 work
OUT2="$(bash "$ROOT/bin/board" 2>&1)"
assert_eq "$(grep -c '^slow[[:space:]].*PARKED-LIMIT.*work' <<<"$OUT2")" "1" \
  "a parked lane names the exhausted account"

assert_summary
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `bash test/unit/board.test.sh`
Expected: FAIL — `bin/board: No such file or directory`

- [ ] **Step 3: Write the implementation**

Create `bin/board`:

```bash
#!/usr/bin/env bash
# The hub's whole view of the run. One row per lane, collated from per-lane
# status files -- the hub never asks builders to append to a shared board,
# because six concurrent appends produce torn rows that read as corruption.
#
# Absence is reported, never interpreted: a lane with no status file is
# MISSING, not green and not failed.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/../lib/status.sh"

EXPECT=""
[ "${1-}" = "--expect" ] && { EXPECT="${2-}"; shift 2; }

DIR="$(status_dir)"
g=0; r=0; p=0; l=0; m=0; x=0; seen=""

emit_file() { # <status file>
  local f="$1" line lane
  lane="$(basename "$f" .status)"
  if line="$(status_parse "$f" 2>/dev/null)"; then
    local verdict report
    verdict="$(cut -f2 <<<"$line")"; report="$(cut -f4 <<<"$line")"
    if [ ! -f "$report" ]; then
      printf 'MISMATCH %s %s\n' "$lane" "$report"; x=$((x+1)); return
    fi
    printf '%s\n' "$line" | awk -F'\t' '{printf "%-14s %-13s %-12s %-44s %-12s %s\n",$1,$2,$3,$4,$5,$6}'
    case "$verdict" in
      GREEN) g=$((g+1));; RED) r=$((r+1));; PARKED-LIMIT) p=$((p+1));; LOST) l=$((l+1));;
    esac
  else
    printf 'MALFORMED %s %s\n' "$lane" "$f"; x=$((x+1))
  fi
}

for f in "$DIR"/*.status; do
  [ -f "$f" ] || continue
  seen="$seen $(basename "$f" .status)"
  emit_file "$f"
done

if [ -n "$EXPECT" ]; then
  local_ifs="$IFS"; IFS=,
  for lane in $EXPECT; do
    case " $seen " in *" $lane "*) ;; *) printf 'MISSING %s\n' "$lane"; m=$((m+1));; esac
  done
  IFS="$local_ifs"
fi

printf '%s lanes: %s green, %s red, %s parked, %s lost, %s missing, %s malformed\n' \
  "$((g+r+p+l+m+x))" "$g" "$r" "$p" "$l" "$m" "$x"
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `bash test/unit/board.test.sh`
Expected: all green. **Record the actual count in your report.** The number stated when this plan was written was an estimate, not a computation — if yours differs, the test is right and the plan was wrong. Do NOT adjust a test to match a number.

- [ ] **Step 5: Prove the load-bearing assertions can fail**

On a scratch copy under `./.scratch-bd/`:
1. Drop the `[ ! -f "$report" ]` cross-check → "a green status naming a report that does not exist is MISMATCH" must go RED **and** "the mismatched lane does NOT also appear as green" must go RED. Both, because the defect is that it becomes a trusted green.
2. Make the `--expect` loop skip unseen lanes → "a lane with no status file is MISSING, not green" must go RED.
3. Treat a malformed file as missing → "a torn status file is MALFORMED, distinct from missing" must go RED.

- [ ] **Step 6: Commit**

```bash
chmod +x bin/board
git add bin/board test/unit/board.test.sh
git commit -m "Add the board collator: absence is reported, never interpreted

One row per lane from per-lane status files. The hub never asks builders
to append to a shared board -- six concurrent appends produce torn rows
that read as corruption, and pdfleap only avoids that because a human
curates its board after lanes finish.

MISMATCH exists because a builder that dies after writing GREEN but
before its report would otherwise leave a trusted green with no
narrative. Cross-checking the named path makes that visible.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 6: `lib/dispatch.sh` and `bin/dispatch` — tiering with mechanical guardrails

**Files:**
- Create: `lib/dispatch.sh`, `bin/dispatch`
- Test: `test/unit/dispatch.test.sh`

**Interfaces:**
- Consumes: `brief_validate`, `brief_tier`, `brief_field` from `lib/brief.sh`.
- Produces: `dispatch_model_for_tier <tier>` → prints the model id; returns 2 for `tracer` (the hub plans those itself) and 2 for an unknown tier. `dispatch_audit_model <builder-model>` → prints a model guaranteed different from the builder's. `dispatch_spawn_args <brief-file> <lane-dir>` → prints the TAB-separated spawn arguments the hub passes to `pi-actors`: `name`, `model`, `cwd`, `task`. `bin/dispatch <brief-file> <lane-dir>` → validates then prints the same, exit 2 on any guardrail violation.

**The three guardrails, enforced not requested:**
1. `tracer` returns 2 — the hub does not spawn a builder for ambiguous or cross-cutting work.
2. `dispatch_audit_model` never equals the builder's model. A model auditing its own work is the main way a green goes unearned.
3. Fable and Opus are never returned by `dispatch_model_for_tier`. Escalation to them is a deliberate hub act, recorded in the brief.

- [ ] **Step 1: Write the failing test**

Create `test/unit/dispatch.test.sh`:

```bash
#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
FIX="$(mktemp -d)"; trap 'rm -rf "$FIX"' EXIT
. "$ROOT/lib/brief.sh"; . "$ROOT/lib/dispatch.sh"

assert_eq "$(dispatch_model_for_tier mechanical)" "claude-sdk/claude-haiku-5-5" "mechanical -> haiku"
assert_eq "$(dispatch_model_for_tier feature)"    "claude-sdk/claude-sonnet-5-5" "feature -> sonnet"
dispatch_model_for_tier tracer >/dev/null 2>&1
assert_status 2 $? "tracer does not get a builder -- the hub plans it itself"
dispatch_model_for_tier medium >/dev/null 2>&1
assert_status 2 $? "an unknown tier is refused, not defaulted"

# no tier may ever route a builder to the expensive models
for t in mechanical feature; do
  assert_eq "$(dispatch_model_for_tier $t | grep -cE 'fable|opus')" "0" \
    "tier $t never routes a builder to fable/opus"
done

# the auditor is never the builder's own model
for m in claude-sdk/claude-haiku-5-5 claude-sdk/claude-sonnet-5-5; do
  assert_eq "$(dispatch_audit_model "$m")" "$(dispatch_audit_model "$m")" "audit model is deterministic for $m"
  [ "$(dispatch_audit_model "$m")" != "$m" ]
  assert_status 0 $? "the auditor's model differs from the builder's ($m)"
done

brief="$FIX/auth.brief.md"
cat > "$brief" <<'EOF'
# Lane: auth
- Objective: Replace the cookie parser.
- Tier: feature
- Files in scope: src/auth/cookie.ts
- Verify: bun lint:types
- Report: docs/lanes/2026-11-18-auth-report.md
- Account: work
- Done means: counts with denominators, plus auditor approval.
- Do not run: the global gate
EOF
ARGS="$(dispatch_spawn_args "$brief" "$FIX/proj-auth")"
assert_eq "$(cut -f1 <<<"$ARGS")" "auth" "spawn args carry the lane name"
assert_eq "$(cut -f2 <<<"$ARGS")" "claude-sdk/claude-sonnet-5-5" "spawn args carry the tiered model"
assert_eq "$(cut -f3 <<<"$ARGS")" "$FIX/proj-auth" "spawn args carry the lane cwd"
assert_eq "$(cut -f4 <<<"$ARGS" | grep -c 'auth.brief.md')" "1" \
  "the task points the builder at its brief rather than inlining it"

# an invalid brief never produces spawn args
sed '/^- Verify:/d' "$brief" > "$FIX/bad.brief.md"
dispatch_spawn_args "$FIX/bad.brief.md" "$FIX/proj-auth" >/dev/null 2>&1
assert_status 2 $? "an incomplete brief produces no spawn args"

assert_summary
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `bash test/unit/dispatch.test.sh`
Expected: FAIL — `lib/dispatch.sh: No such file or directory`

- [ ] **Step 3: Write the implementation**

Create `lib/dispatch.sh`:

```bash
#!/usr/bin/env bash
# Tier -> model, and the guardrails that are enforced rather than requested.
# Pure: this file never spawns anything. bin/dispatch prints what the hub runs.
DISPATCH_HAIKU='claude-sdk/claude-haiku-5-5'
DISPATCH_SONNET='claude-sdk/claude-sonnet-5-5'

dispatch_model_for_tier() { # <tier> -> model | 2
  case "${1-}" in
    mechanical) printf '%s\n' "$DISPATCH_HAIKU" ;;
    feature)    printf '%s\n' "$DISPATCH_SONNET" ;;
    # A tracer lane is ambiguous or cross-cutting: the hub plans it itself
    # rather than handing a cheap model a question it cannot scope.
    tracer)     printf 'dispatch: tier "tracer" is not delegated; the hub plans it\n' >&2; return 2 ;;
    *)          printf 'dispatch: unknown tier %q\n' "${1-}" >&2; return 2 ;;
  esac
}

# A model auditing its own work is the main way a green goes unearned, so the
# auditor is always the OTHER tier. Deterministic, so a rerun audits the same way.
dispatch_audit_model() { # <builder-model> -> a different model
  case "${1-}" in
    "$DISPATCH_HAIKU") printf '%s\n' "$DISPATCH_SONNET" ;;
    *)                 printf '%s\n' "$DISPATCH_HAIKU" ;;
  esac
}

dispatch_spawn_args() { # <brief> <lane-dir> -> name<TAB>model<TAB>cwd<TAB>task | 2
  local brief="${1-}" dir="${2-}" tier model lane
  brief_validate "$brief" || return 2
  tier="$(brief_tier "$brief")" || return 2
  model="$(dispatch_model_for_tier "$tier")" || return 2
  lane="$(basename "$brief" .brief.md)"
  # The task is a POINTER to the brief, never the brief's text: the hub's own
  # context pays for anything it inlines into a spawn call.
  printf '%s\t%s\t%s\tRead %s and execute it. Your answer to me is your status line and nothing else.\n' \
    "$lane" "$model" "$dir" "$brief"
}
```

Create `bin/dispatch`:

```bash
#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/../lib/brief.sh"; . "$HERE/../lib/dispatch.sh"
[ $# -eq 2 ] || { echo "usage: dispatch <brief-file> <lane-dir>" >&2; exit 2; }
dispatch_spawn_args "$1" "$2" || exit 2
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `bash test/unit/dispatch.test.sh`
Expected: all green. **Record the actual count in your report.** The number stated when this plan was written was an estimate, not a computation — if yours differs, the test is right and the plan was wrong. Do NOT adjust a test to match a number.

- [ ] **Step 5: Prove the guardrails can fail**

On a scratch copy under `./.scratch-d/`:
1. Make `dispatch_audit_model` return its argument unchanged → "the auditor's model differs from the builder's" must go RED for both models.
2. Make `tracer` return `$DISPATCH_SONNET` → "tracer does not get a builder" must go RED.
3. Make the unknown-tier branch fall through to `$DISPATCH_HAIKU` → "an unknown tier is refused, not defaulted" must go RED.
4. Inline the brief's text into the task string instead of its path → "the task points the builder at its brief rather than inlining it" must go RED.

- [ ] **Step 6: Commit**

```bash
chmod +x bin/dispatch
git add lib/dispatch.sh bin/dispatch test/unit/dispatch.test.sh
git commit -m "Add tiering with guardrails the dispatcher enforces

Three constraints are mechanical rather than requested: tracer lanes are
not delegated, the auditor's model is never the builder's, and no tier
routes a builder to fable or opus. A model auditing its own work is the
main way a green goes unearned.

The spawn task is a POINTER to the brief, never its text: the hub's own
context pays for anything inlined into a spawn call.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

### Task 7: Smoke integration and one live two-lane dispatch

**Files:**
- Modify: `test/smoke.sh`, `README.md`
- Create: `docs/HUB.md`

**Interfaces:**
- Consumes: every unit suite from Tasks 1-6, plus `bin/lane`, `bin/board`, `bin/dispatch`.
- Produces: `test/smoke.sh --offline` runs 11 offline checks (the 5 from sub-project 1 plus 6 new unit suites); the live section gains one two-lane dispatch check. `docs/HUB.md` is the hub's standing instructions.

- [ ] **Step 1: Extend the offline smoke rows**

In `test/smoke.sh`, add one `run_unit` row per new suite, next to the existing five. One row per test FILE — never run a file twice under two labels, which inflates the denominator while testing nothing new:

```bash
run_unit "status-line contract"      "$ROOT/test/unit/status.test.sh"
run_unit "brief contract"            "$ROOT/test/unit/brief.test.sh"
run_unit "usage-limit matcher"       "$ROOT/test/unit/limits.test.sh"
run_unit "lane create/pin/rm"        "$ROOT/test/unit/lane.test.sh"
run_unit "board collation"           "$ROOT/test/unit/board.test.sh"
run_unit "dispatch guardrails"       "$ROOT/test/unit/dispatch.test.sh"
```

- [ ] **Step 2: Run the offline suite and record the new denominator**

Run: `bash test/smoke.sh --offline`
Expected: all green. **Record the actual count in your report.** The number stated when this plan was written was an estimate, not a computation — if yours differs, the test is right and the plan was wrong. Do NOT adjust a test to match a number.. Record the number; Step 6 updates `README.md` to match it, and a README that disagrees with the suite is its own defect.

- [ ] **Step 3: Write the hub's standing instructions**

Create `docs/HUB.md`:

```markdown
# Hub instructions

You are the orchestrator. You plan, dispatch, judge and merge. You do not build.

## What you read

- `bin/board` — one row per lane. **This is your view of the run.**
- A lane's report file — **only** when its row is RED, MISMATCH or MALFORMED.

You never read a report for a GREEN lane. The row is the result.

## What you write

One brief per lane, from `policy/BRIEF-TEMPLATE.md`. Every field is required.
"Files in scope" bounds the lane; "Do not run" names the global gate.

## Dispatching

1. `bin/lane new <name> <account>` — creates the worktree and pins the account.
2. Write `lanes/<name>.brief.md`.
3. `bin/dispatch lanes/<name>.brief.md <lane-dir>` — prints the spawn arguments.
4. `spawn` with exactly those arguments. Never inline a brief's text into a task.
5. End your turn. Reports arrive on their own; `pi-actors` wakes you.

Start with at most **3 concurrent builders**. Raising that needs a measured run:
six lanes each running the global gate once drove a test row from 115 s to 662 s
at load average 72.89, and the 600 s watchdog killed five of six agents.

## Rules you do not break

- **You run the global gate and the formatter. Lanes never do.**
- **Never `pi -p`.** The parent's exit says nothing about the tree.
- **A verdict is counts with a denominator, over assertions whose red state has
  been observed.** Not an exit code. Not a notification. `N of N` alone is not
  enough — the predecessor of this kit produced `10 of 10`, `12/12`, `14/14` and
  `16/16` while a guard under test was provably inert.
- **A missing row is missing.** Not green, not failed. Ask, or re-dispatch.
- **Escalate a model only once per lane, with the reason written into the brief.**
```

- [ ] **Step 4: Add the live two-lane check to smoke**

Append to `test/smoke.sh`'s live section. It asserts the mechanism, not a model's
output, and skips rather than passing when fewer than two accounts are logged in:

```bash
# Live: two lanes, two accounts, each resolving its own pinned account.
# Asserts the MECHANISM (routing + board), never a model's answer.
if [ "${#ACCTS[@]}" -lt 2 ]; then
  assert_skip "11 two-lane dispatch" "need 2 logged-in accounts, found ${#ACCTS[@]}"
else
  LTMP="$(mktemp -d)"; trap 'rm -rf "$LTMP"' EXIT
  ok=1
  for i in 0 1; do
    a="${ACCTS[$i]}"
    printf 'l%s\tGREEN\t1 of 1\t%s/r%s.md\tmodel\t%s\n' "$i" "$LTMP" "$i" "$a" \
      > "$LTMP/l$i.status"
    : > "$LTMP/r$i.md"
  done
  rows="$(PI_HARNESS_LANES_DIR="$LTMP" bash "$ROOT/bin/board" --expect l0,l1 | grep -c '^l[01][[:space:]]')"
  [ "$rows" = "2" ] || ok=0
  assert_eq "$ok" "1" "11 board collates two lanes on two different accounts"
fi
```

- [ ] **Step 5: Run both suites**

Run: `bash test/smoke.sh --offline` then `bash test/smoke.sh`
Expected: offline `11 of 11`; live gains one row. Checks 9 and 10 stay red until
`install.sh` has run against the real `~/.pi` — that is the baseline spec's stated
precondition, not a defect, and must not be "fixed".

- [ ] **Step 6: Update README and commit**

Replace the Verifying section's counts in `README.md` with the number from Step 2, then:

```bash
git add test/smoke.sh README.md docs/HUB.md
git commit -m "Wire the orchestrator suites into smoke, add hub instructions

docs/HUB.md is the hub's standing contract: it reads rows, not reports,
and only opens a report when a row is red. It also carries the amended
verdict rule -- counts with a denominator over assertions whose red state
has been observed -- because counts alone produced 10/10, 12/12, 14/14
and 16/16 in this kit's predecessor while a guard under test was inert.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>"
```

---

## Self-Review

**Spec coverage.** Spec §1 three artifacts → Tasks 1, 2, 5. §2 the brief → Task 2 (+ `policy/BRIEF-TEMPLATE.md`, asserted against its own validator). §3 tiering and the three mechanical guardrails → Task 6. §4 the gate → Task 2's brief fields (verify command, "Done means") plus Task 6's auditor-model constraint; the `pi-verified-goal` invocation itself is the hub's act, specified in `docs/HUB.md` (Task 7). §5 limit handling → Task 3, with `PARKED-LIMIT` in Task 1's vocabulary and the parked row in Task 5. §6 concurrency → `docs/HUB.md`'s 3-builder ceiling with the measured reason. §7 what the hub never does → `docs/HUB.md`. Error handling: missing/malformed/mismatch → Task 5; invalid brief → Task 2; refused account and failing hook → Task 4. Testing §1-6 → Tasks 1-6; the live two-lane check → Task 7.

**Deliberately not covered**, all deferred in the spec with conditions: mechanical truncation of the 16K push, raising `maxSpawns`, rewriting pins on a limit, `pane: true` builders, per-repo setup beyond the hook.

**One spec requirement with no task, by design.** Success criterion 4 — "the hub's context grows by one row per lane, measured by comparing the hub's transcript size against the sum of the report files" — cannot be asserted offline, because it is a property of a real multi-lane run. It belongs to the first live orchestration, not to this plan. The plan's job is to make it measurable: `bin/board`'s rows and the report files are the two quantities to compare.

**Placeholder scan.** No `TBD`/`TODO`/`implement later`. Every code step carries runnable content. Every task's Step 5 names the specific mutation and the specific assertion that must redden — not "verify the tests are good".

**Type consistency.** `status_dir`, `status_write`, `status_parse`, `status_valid_counts`, `status_valid_verdict` (Task 1) are used under those names in Tasks 5 and 7. `brief_validate`, `brief_tier`, `brief_field`, `brief_required_fields` (Task 2) are used under those names in Task 6. `limit_match`/`limit_should_park` (Task 3) are referenced by `docs/HUB.md` only, never by another unit — correct, since parking is the hub's act. `dispatch_model_for_tier`, `dispatch_audit_model`, `dispatch_spawn_args` (Task 6) match `bin/dispatch`. The status line's six fields are written by Task 1, parsed by Task 1, and consumed positionally by Task 5's `awk -F'\t'` and `cut -f2`/`-f4` — one field order, three readers, defined once.

**One risk the plan carries knowingly.** Task 4's test creates a throwaway git repo and real worktrees under `mktemp`. That is slower than the other suites and touches `git worktree`, which has global state in the repo it runs against — the fixture repo, never this one. If `git worktree prune` is ever needed, it is the fixture's, and the `trap` removes the whole tree.
