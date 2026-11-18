#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/test/lib/assert.sh"
. "$ROOT/test/lib/env.sh"
FIX="$(mktemp -d)"; trap 'pi_harness_rm_wrapdir; rm -rf "$FIX"' EXIT
. "$ROOT/lib/brief.sh"; . "$ROOT/lib/dispatch.sh"

assert_eq "$(dispatch_model_for_tier mechanical)" "claude-sdk/claude-haiku-5-5" "mechanical -> haiku"
assert_eq "$(dispatch_model_for_tier feature)"    "claude-sdk/claude-sonnet-5-5" "feature -> sonnet"
dispatch_model_for_tier tracer >/dev/null 2>&1
assert_status 2 $? "tracer does not get a builder -- the hub plans it itself"
dispatch_model_for_tier medium >/dev/null 2>&1
assert_status 2 $? "an unknown tier is refused, not defaulted"

# no tier may ever route a builder to the expensive models.
# Non-empty is asserted FIRST: grep -c over nothing yields 0, which is the
# same "0" the passing case prints -- so an empty/failed model would
# otherwise satisfy this check for free.
for t in mechanical feature; do
  model="$(dispatch_model_for_tier "$t")"
  assert_eq "$([ -n "$model" ] && echo yes || echo no)" "yes" \
    "tier $t returns a non-empty model"
  assert_eq "$(printf '%s' "$model" | grep -cE 'fable|opus')" "0" \
    "tier $t never routes a builder to fable/opus"
done

# the auditor is never the builder's own model. Each property is asserted
# separately and all require non-emptiness: a function returning '' would
# otherwise make "differs" pass trivially (empty differs from everything)
# and "deterministic" pass trivially (empty equals empty).
dispatch_test_is_known_model() { # <value> -> 0 if one of the two known models
  local v="${1-}" k
  for k in claude-sdk/claude-haiku-5-5 claude-sdk/claude-sonnet-5-5; do
    [ "$v" = "$k" ] && return 0
  done
  return 1
}
for m in claude-sdk/claude-haiku-5-5 claude-sdk/claude-sonnet-5-5; do
  first="$(dispatch_audit_model "$m")"
  second="$(dispatch_audit_model "$m")"

  assert_eq "$([ -n "$first" ] && echo yes || echo no)" "yes" \
    "the auditor's model for $m is non-empty"

  [ -n "$first" ] && [ "$first" = "$second" ]
  assert_status 0 $? "audit model is deterministic for $m"

  [ -n "$first" ] && [ "$first" != "$m" ]
  assert_status 0 $? "the auditor's model differs from the builder's ($m)"

  dispatch_test_is_known_model "$first"
  assert_status 0 $? "the auditor's model is one of the two known models ($m)"
done

brief="$FIX/auth.brief.md"
cat > "$brief" <<EOF
# Lane: auth
- Objective: Replace the cookie parser.
- Tier: feature
- Files in scope: src/auth/cookie.ts
- Verify: bun lint:types
- Report: $FIX/docs/lanes/2026-11-18-auth-report.md
- Status: $FIX/lanes/auth.status
- Account: work
- Done means: counts with denominators.
- Do not run: the global gate
EOF
ARGS="$(dispatch_spawn_args "$brief" "$FIX/proj-auth")"
# Shape of the line is asserted BEFORE any individual field: cut on an
# empty or multi-line string yields empty/garbage for every -f, so any
# per-field comparison against empty would otherwise pass by accident.
assert_eq "$([ -n "$ARGS" ] && echo yes || echo no)" "yes" \
  "spawn args line is non-empty"
assert_eq "$(awk 'END{print NR}' <<<"$ARGS")" "1" \
  "spawn args is exactly one line"
assert_eq "$(awk -F'\t' 'NR==1{print NF}' <<<"$ARGS")" "4" \
  "spawn args line has exactly four tab-separated fields"
assert_eq "$(cut -f1 <<<"$ARGS")" "auth" "spawn args carry the lane name"
assert_eq "$(cut -f2 <<<"$ARGS")" "claude-sdk/claude-sonnet-5-5" "spawn args carry the tiered model"
assert_eq "$(cut -f3 <<<"$ARGS")" "$FIX/proj-auth" "spawn args carry the lane cwd"
assert_eq "$(cut -f4 <<<"$ARGS" | grep -c 'auth.brief.md')" "1" \
  "the task points the builder at its brief rather than inlining it"

# --- Critical 1a: the brief path in the task string must be ABSOLUTE ---
# Measured before this fix: the path was interpolated verbatim, docs/HUB.md
# prescribed the relative `lanes/<name>.brief.md`, and the builder's cwd is
# the sibling lane worktree -- so "brief readable from the lane" was NO.
TASK="$(cut -f4 <<<"$ARGS")"
BRIEF_IN_TASK="$(sed -E 's/^Read (.*) and execute it\..*$/\1/' <<<"$TASK")"
assert_eq "$([ -n "$BRIEF_IN_TASK" ] && [ "$BRIEF_IN_TASK" != "$TASK" ] && echo yes || echo no)" "yes" \
  "the brief path can be extracted from the task string (the Read <path> shape holds)"
assert_eq "$(printf '%s' "$BRIEF_IN_TASK" | cut -c1)" "/" \
  "the brief path in the task string is absolute (starts with /)"

# The real property, not a proxy for it: a builder standing somewhere ELSE
# can read the file the task names. A relative path satisfies "non-empty"
# and even "contains auth.brief.md"; only this fails for it.
OTHERCWD="$FIX/elsewhere"; mkdir -p "$OTHERCWD"
assert_eq "$( (cd "$OTHERCWD" && [ -r "$BRIEF_IN_TASK" ] && echo readable || echo unreadable) )" "readable" \
  "a builder with cwd set elsewhere can read the brief the task names"
assert_eq "$( (cd "$OTHERCWD" && grep -c '^- Tier: feature' "$BRIEF_IN_TASK" 2>/dev/null || echo 0) )" "1" \
  "and reads the RIGHT file from there, not merely some readable path"

# A RELATIVE brief argument must still yield an absolute path in the task:
# the hub typing `lanes/auth.brief.md` is exactly how this shipped broken.
REL_ARGS="$( cd "$FIX" && dispatch_spawn_args "auth.brief.md" "$FIX/proj-auth" )"
REL_TASK_PATH="$(cut -f4 <<<"$REL_ARGS" | sed -E 's/^Read (.*) and execute it\..*$/\1/')"
assert_eq "$(printf '%s' "$REL_TASK_PATH" | cut -c1)" "/" \
  "a RELATIVE brief argument is resolved to absolute before interpolation"
assert_eq "$( (cd "$OTHERCWD" && [ -r "$REL_TASK_PATH" ] && echo readable || echo unreadable) )" "readable" \
  "the resolved path from a relative argument is readable from another cwd"

# --- Critical 4: the task must also tell the builder where status_write lives.
# status_write is a shell function; the lane worktree holds no copy of this
# kit, and spawn has no env argument, so an absolute lib path is the only way.
LIBPATH="$(sed -E 's/^.*Source ([^ ]*lib\/status\.sh).*$/\1/' <<<"$TASK")"
assert_eq "$([ "$LIBPATH" != "$TASK" ] && echo yes || echo no)" "yes" \
  "the task names lib/status.sh so the builder can source status_write"
assert_eq "$(printf '%s' "$LIBPATH" | cut -c1)" "/" \
  "the lib/status.sh path in the task is absolute"
assert_eq "$( (cd "$OTHERCWD" && [ -r "$LIBPATH" ] && echo readable || echo unreadable) )" "readable" \
  "a builder elsewhere can read the status writer the task names"
assert_eq "$( (cd "$OTHERCWD" && . "$LIBPATH" && type status_write >/dev/null 2>&1 && echo defined || echo missing) )" \
  "defined" "sourcing that path from another cwd actually defines status_write"
assert_eq "$(grep -c 'status_write' <<<"$TASK")" "1" \
  "the task names status_write by name, so the builder cannot invent its own format"

# an invalid brief never produces spawn args
sed '/^- Verify:/d' "$brief" > "$FIX/bad.brief.md"
dispatch_spawn_args "$FIX/bad.brief.md" "$FIX/proj-auth" >/dev/null 2>&1
assert_status 2 $? "an incomplete brief produces no spawn args"

assert_summary
